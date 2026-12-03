// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {
    FEE_REASON_BASE,
    HookConfig,
    Position,
    RISK_FLAG_HEDGE_NEEDED,
    RiskState,
    RiskUpdate,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";
import {MockCuratedHook} from "../mocks/MockCuratedHook.sol";

/// @notice C2 fuzz: Δ_book and capital against LPMath, the hedge-band rule, and the fee formula.
contract RiskEngineFuzzTest is Test {
    RiskEngine internal engine;
    address internal hook;
    address internal strategy = makeAddr("strategy");
    address internal reporter = makeAddr("reporter");

    function setUp() public {
        engine = new RiskEngine(address(this), 0.5e18, 330);
        MockCuratedHook h = new MockCuratedHook();
        HookConfig memory c;
        c.maxOracleAge = 360;
        h.setConfig(c);
        hook = address(h);
        engine.bind(hook, strategy, reporter);
    }

    function _position(int24 tl, uint24 width, uint128 l, uint256 idle)
        internal
        returns (int24, int24, uint128, uint256)
    {
        tl = int24(bound(tl, -276_000, -161_000));
        int24 tu = tl + int24(uint24(bound(width, 1, 20_000)));
        l = uint128(bound(l, 1, 1e27));
        idle = bound(idle, 0, 1e24);
        vm.prank(strategy);
        engine.setPosition(Position(tl, tu, l, bytes32(0)), idle);
        return (tl, tu, l, idle);
    }

    function _rec(int24 tick) internal pure returns (SwapRecord memory r) {
        r.sqrtPriceX96After = TickMath.getSqrtPriceAtTick(tick);
        r.tickAfter = tick;
        r.amount1 = -1e6;
        r.feePips = 3000;
        r.oraclePrice = 3000e18;
        r.feeReason = FEE_REASON_BASE;
    }

    function testFuzz_deltaBookAndBand_matchLPMath(int24 tl, uint24 w, uint128 l, uint256 idle, int24 t, uint256 band)
        public
    {
        uint256 idleEth;
        int24 tu;
        (tl, tu, l, idleEth) = _position(tl, w, l, idle);
        t = int24(bound(t, tl - 5000, tu + 5000));
        band = bound(band, 0.5e18, 1e18);
        engine.setHedgeBand(band);

        SwapRecord memory r = _rec(t);
        vm.prank(hook);
        RiskUpdate memory u = engine.recordSwap(r);

        assertEq(u.deltaBook, int256(LPMath.deltaRaw(r.sqrtPriceX96After, tl, tu, l) + idleEth), "deltaBook");
        assertEq(u.band, FullMath.mulDiv(band, LPMath.valueRaw(r.sqrtPriceX96After, tl, tu, l), 10_000e18), "band");
        assertEq(engine.deltaBookAt(r.sqrtPriceX96After), u.deltaBook);
        assertEq(engine.riskState().deltaBook, u.deltaBook);
        assertEq(engine.hedgeBand(), u.band);
    }

    function testFuzz_hedgeNeeded_iffGapBeyondBand(int24 tl, uint24 w, uint128 l, int96 hedge) public {
        int24 tu;
        (tl, tu, l,) = _position(tl, w, l, 0);
        vm.prank(reporter);
        engine.setHedgePosition(hedge);
        vm.prank(hook);
        RiskUpdate memory u = engine.recordSwap(_rec(tl + (tu - tl) / 2));
        int256 gap = u.deltaBook + int256(hedge);
        uint256 absGap = gap < 0 ? uint256(-gap) : uint256(gap);
        assertEq(u.flags & RISK_FLAG_HEDGE_NEEDED != 0, absGap > u.band);
        assertEq(u.hedgePosition, hedge);
    }

    function testFuzz_fees_andVolume(
        bool zeroForOne,
        uint128 a0,
        uint128 a1,
        uint24 feePips,
        uint256 price,
        bool flagged
    ) public {
        a0 = uint128(bound(a0, 0, 1e24));
        a1 = uint128(bound(a1, 0, 1e15));
        feePips = uint24(bound(feePips, 0, 100_000));
        price = bound(price, 0, 1e23);
        SwapRecord memory r = _rec(-196_000);
        (r.zeroForOne, r.amount0, r.amount1, r.feePips, r.oraclePrice, r.flagged) =
        (zeroForOne, -int128(a0), int128(a1), feePips, price, flagged);
        vm.prank(hook);
        engine.recordSwap(r);

        uint256 expectedFee;
        if (zeroForOne) {
            uint256 p = price != 0 ? price : LPMath.priceWadFromSqrtPriceX96(r.sqrtPriceX96After);
            expectedFee = FullMath.mulDiv(FullMath.mulDiv(a0, feePips, 1e6), p, 1e30);
        } else {
            expectedFee = FullMath.mulDiv(a1, feePips, 1e6);
        }
        RiskState memory s = engine.riskState();
        assertEq(flagged ? s.flaggedVolumeUsdc : s.unflaggedVolumeUsdc, a1);
        assertEq(flagged ? s.flaggedFeesUsdc : s.unflaggedFeesUsdc, expectedFee);
        assertEq(s.flaggedSwapCount, flagged ? 1 : 0);
    }
}
