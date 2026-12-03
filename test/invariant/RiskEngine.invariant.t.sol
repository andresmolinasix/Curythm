// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    FEE_REASON_TRIGGER_FAILED,
    HookConfig,
    Position,
    RiskState,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

/// @dev Acts as hook, strategy and reporter; keeps ghost totals computed from the records it sends.
contract RiskEngineHandler is Test {
    RiskEngine public engine;
    uint256 public swaps;
    uint256 public flaggedSwaps;
    uint256 public flaggedVolume;
    uint256 public unflaggedVolume;
    uint256 public flaggedFees;
    uint256 public unflaggedFees;
    uint256 public alerts;
    uint256 public stale;
    uint256 public failOpen;
    RiskState public prev;
    bool public monotone = true;

    constructor(RiskEngine engine_) {
        engine = engine_;
    }

    function recordSwap(
        bool zeroForOne,
        uint128 a0,
        uint128 a1,
        uint24 feePips,
        uint256 price,
        uint256 age,
        uint8 reasonSeed,
        int24 tick
    ) external {
        a0 = uint128(bound(a0, 0, 1e24));
        a1 = uint128(bound(a1, 0, 1e15));
        feePips = uint24(bound(feePips, 0, 100_000));
        price = bound(price, 0, 1e23);
        tick = int24(bound(tick, -276_000, -161_000));
        uint8[5] memory reasons = [
            FEE_REASON_BASE,
            FEE_REASON_SURCHARGED,
            FEE_REASON_ORACLE_FAILED,
            FEE_REASON_ORACLE_STALE,
            FEE_REASON_TRIGGER_FAILED
        ];
        uint8 reason = reasons[reasonSeed % 5];
        if (reason == FEE_REASON_ORACLE_FAILED) (price, age) = (0, type(uint256).max);
        else if (reason == FEE_REASON_ORACLE_STALE) age = bound(age, 361, 10_000);
        else age = bound(age, 0, 360);
        bool flagged = reason == FEE_REASON_SURCHARGED;

        SwapRecord memory r = SwapRecord({
            zeroForOne: zeroForOne,
            amount0: zeroForOne ? -int128(a0) : int128(a0),
            amount1: zeroForOne ? int128(a1) : -int128(a1),
            feePips: feePips,
            multiplierWad: flagged ? 2e18 : 1e18,
            flagged: flagged,
            oraclePrice: price,
            oracleAge: age,
            sqrtPriceX96After: TickMath.getSqrtPriceAtTick(tick),
            tickAfter: tick,
            feeReason: reason
        });
        engine.recordSwap(r);

        uint256 fee;
        if (zeroForOne) {
            uint256 p = price != 0 ? price : LPMath.priceWadFromSqrtPriceX96(r.sqrtPriceX96After);
            fee = FullMath.mulDiv(FullMath.mulDiv(a0, feePips, 1e6), p, 1e30);
        } else {
            fee = FullMath.mulDiv(a1, feePips, 1e6);
        }
        ++swaps;
        if (flagged) (++flaggedSwaps, flaggedVolume += a1, flaggedFees += fee);
        else (unflaggedVolume += a1, unflaggedFees += fee);
        if (reason == FEE_REASON_ORACLE_FAILED || reason == FEE_REASON_TRIGGER_FAILED) ++failOpen;
        if (reason == FEE_REASON_ORACLE_STALE) ++stale;
        if (reason != FEE_REASON_ORACLE_FAILED && age > engine.oracleAlertAge()) ++alerts;
        _checkMonotone();
    }

    function setPosition(int24 tl, uint24 width, uint128 l, uint256 idle) external {
        tl = int24(bound(tl, -276_000, -161_000));
        int24 tu = tl + int24(uint24(bound(width, 1, 20_000)));
        engine.setPosition(Position(tl, tu, uint128(bound(l, 0, 1e27)), bytes32(0)), bound(idle, 0, 1e24));
        _checkMonotone();
    }

    function setHedgePosition(int96 h) external {
        engine.setHedgePosition(h);
        _checkMonotone();
    }

    function _checkMonotone() internal {
        RiskState memory s = engine.riskState();
        if (
            s.swapCount < prev.swapCount || s.flaggedSwapCount < prev.flaggedSwapCount
                || s.flaggedVolumeUsdc < prev.flaggedVolumeUsdc || s.unflaggedVolumeUsdc < prev.unflaggedVolumeUsdc
                || s.flaggedFeesUsdc < prev.flaggedFeesUsdc || s.unflaggedFeesUsdc < prev.unflaggedFeesUsdc
                || s.oracleAlertCount < prev.oracleAlertCount || s.oracleStaleCount < prev.oracleStaleCount
                || s.failOpenCount < prev.failOpenCount || s.lastUpdate < prev.lastUpdate
        ) monotone = false;
        prev = s;
    }
}

/// @notice C2 invariants: accumulators equal the sum of what the hook sent, never decrease, and flagged ≤ total.
contract RiskEngineInvariantTest is Test {
    RiskEngine internal engine;
    RiskEngineHandler internal handler;

    function setUp() public {
        engine = new RiskEngine(address(this), 0.5e18, 330);
        handler = new RiskEngineHandler(engine);
        // The bound hook must expose config().maxOracleAge > oracleAlertAge (bind checks it); stub it here.
        HookConfig memory hc;
        hc.maxOracleAge = 360;
        vm.mockCall(address(handler), abi.encodeCall(ICuratedHook.config, ()), abi.encode(hc));
        engine.bind(address(handler), address(handler), address(handler));
        targetContract(address(handler));
    }

    function invariant_countersMatchGhosts() public view {
        RiskState memory s = engine.riskState();
        assertEq(s.swapCount, handler.swaps());
        assertEq(s.flaggedSwapCount, handler.flaggedSwaps());
        assertEq(s.oracleAlertCount, handler.alerts());
        assertEq(s.oracleStaleCount, handler.stale());
        assertEq(s.failOpenCount, handler.failOpen());
    }

    function invariant_flowsMatchGhosts() public view {
        RiskState memory s = engine.riskState();
        assertEq(s.flaggedVolumeUsdc, handler.flaggedVolume());
        assertEq(s.unflaggedVolumeUsdc, handler.unflaggedVolume());
        assertEq(s.flaggedFeesUsdc, handler.flaggedFees());
        assertEq(s.unflaggedFeesUsdc, handler.unflaggedFees());
    }

    function invariant_flaggedNeverExceedsTotal() public view {
        RiskState memory s = engine.riskState();
        assertLe(s.flaggedSwapCount, s.swapCount);
    }

    function invariant_countersNeverDecrease() public view {
        assertTrue(handler.monotone());
    }
}
