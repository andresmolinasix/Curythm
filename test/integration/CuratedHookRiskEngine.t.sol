// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm} from "forge-std/Vm.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SignedMath} from "@openzeppelin/contracts/utils/math/SignedMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {ALERT_RISK_FAILED, HedgeIntent, HookConfig, Position, RiskState} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {AfterSwapTestBase} from "../unit/CuratedHook.afterSwap.t.sol";

/// @notice The real C2 RiskEngine bound to the hook (mock oracle and trigger), at the §12 budget riskGas cap (73k).
abstract contract RealRiskEngineBase is AfterSwapTestBase {
    RiskEngine internal engine;
    address internal stratMgr = makeAddr("stratMgr");
    address internal reporter = makeAddr("reporter");

    function _setUpRealRisk() internal {
        _setUpAfterSwap();
        engine = new RiskEngine(address(this), 0.5e18, 330);
        engine.bind(address(curatedHook), stratMgr, reporter);
        curatedHook.setRiskEngine(IRiskEngine(address(engine)));
        HookConfig memory c = defaultHookConfig();
        c.riskGas = budgetHookConfig().riskGas;
        c.maxPoolOracleDeviationBps = 10_000;
        curatedHook.setConfig(c);
        _coverageRiskHeadroom();
        _pushPosition(SEED_TICK_LOWER, SEED_TICK_UPPER, 0);
    }

    function _pushPosition(int24 tl, int24 tu, uint256 idleEth) internal {
        vm.prank(stratMgr);
        engine.setPosition(Position(tl, tu, uint128(SEED_LIQUIDITY), bytes32(0)), idleEth);
    }

    function _setHedge(int256 h) internal {
        vm.prank(reporter);
        engine.setHedgePosition(h);
    }
}

/// @notice D4 integration: swaps through the hook move the real RiskEngine's counters (S3), a real hedge-band breach
///         raises HedgeIntentRaised with the engine's values, and leaving the pushed range raises OutOfRange. No swap
///         hits RISK_FAILED at the 73k budget cap.
contract CuratedHookRiskEngineTest is RealRiskEngineBase {
    using StateLibrary for IPoolManager;

    function setUp() public {
        _setUpRealRisk();
    }

    function _swapOk(bool zeroForOne) internal returns (Vm.Log[] memory logs, BalanceDelta delta) {
        (logs, delta) = _swapLogs(zeroForOne);
        _assertNoAlert(logs, ALERT_RISK_FAILED);
    }

    function _abs(int128 v) internal pure returns (uint256) {
        return v < 0 ? uint256(-int256(v)) : uint256(int256(v));
    }

    /// @notice An unflagged ETH sell and a flagged ETH buy: counts, USDC volume and LP fees (ETH-side fee valued at
    ///         the oracle price) land in the right buckets.
    function test_counters_flaggedAndUnflagged() public {
        (, BalanceDelta d1) = _swapOk(true);
        mockTrigger.setMultiplier(2e18);
        (, BalanceDelta d2) = _swapOk(false);

        RiskState memory s = engine.riskState();
        assertEq(s.swapCount, 2);
        assertEq(s.flaggedSwapCount, 1);
        assertEq(s.unflaggedVolumeUsdc, _abs(d1.amount1()));
        assertEq(
            s.unflaggedFeesUsdc,
            Math.mulDiv(Math.mulDiv(_abs(d1.amount0()), 3000, 1e6), oracle.read().price, 1e30),
            "ETH-side fee at the oracle price"
        );
        assertEq(s.flaggedVolumeUsdc, _abs(d2.amount1()));
        assertEq(s.flaggedFeesUsdc, USDC_IN * 6000 / 1e6, "USDC-side fee at 6000 pips");
        assertEq(s.lastUpdate, vm.getBlockTimestamp());
        assertEq(s.failOpenCount, 0);
    }

    /// @notice Oracle-age, stale and fail-open counters follow the hook's record (age max on a failed read is not an
    ///         oracle alert in the engine).
    function test_counters_oracleAndFailOpen() public {
        warpBy(331);
        _swapOk(true);
        warpBy(30);
        _swapOk(false);
        oracle.setMode(FailureModes.Mode.Revert);
        _swapOk(true);
        oracle.setMode(FailureModes.Mode.Normal);
        setOraclePrice(oracle.read().price);
        mockTrigger.setMode(FailureModes.Mode.Revert);
        _swapOk(false);

        RiskState memory s = engine.riskState();
        assertEq(s.swapCount, 4);
        assertEq(s.oracleAlertCount, 2, "331 s and 361 s");
        assertEq(s.oracleStaleCount, 1);
        assertEq(s.failOpenCount, 2, "oracle failed + trigger failed");
    }

    /// @notice No hedge on the books: |Δ_book| > band → HedgeIntentRaised with the engine's Δ_book, hedge and band.
    ///         Hedged to the Δ: no intent.
    function test_hedgeIntent_realBandBreach() public {
        (Vm.Log[] memory logs,) = _swapOk(true);
        HedgeIntent memory h = _hedgeIntent(logs);
        RiskState memory s = engine.riskState();
        assertEq(h.deltaBook, s.deltaBook);
        assertEq(h.hedgePosition, 0);
        assertEq(h.gap, s.deltaBook);
        assertEq(h.band, engine.hedgeBand());
        assertGt(SignedMath.abs(h.gap), h.band, "a real breach");
        assertEq(h.timestamp, vm.getBlockTimestamp());

        _setHedge(-s.deltaBook);
        (logs,) = _swapOk(false);
        assertEq(_count(logs, ICuratedEvents.HedgeIntentRaised.selector), 0, "hedged within the band");
    }

    /// @notice A narrow pushed range: the first swap (no previous tick) and a tiny in-range swap raise nothing; the
    ///         swap that leaves the range raises OutOfRange with the post-swap tick and the pushed range.
    function test_outOfRange_real() public {
        int24 tl = START_TICK - 20;
        int24 tu = START_TICK + 20;
        _pushPosition(tl, tu, 0);
        vm.recordLogs();
        swap(alice, true, -1e12);
        assertEq(_count(vm.getRecordedLogs(), ICuratedHook.OutOfRange.selector), 0);
        vm.recordLogs();
        swap(bob, false, -1e6);
        assertEq(_count(vm.getRecordedLogs(), ICuratedHook.OutOfRange.selector), 0, "still in range");

        (Vm.Log[] memory logs,) = _swapOk(true);
        (, int24 tickAfter,,) = manager.getSlot0(poolId);
        assertLt(tickAfter, tl, "left the range");
        assertEq(_count(logs, ICuratedHook.OutOfRange.selector), 1);
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(curatedHook) && logs[i].topics[0] == ICuratedHook.OutOfRange.selector) {
                (int24 t, int24 lo, int24 hi) = abi.decode(logs[i].data, (int24, int24, int24));
                assertEq(t, tickAfter);
                assertEq(lo, tl);
                assertEq(hi, tu);
            }
        }
    }

    function _hedgeIntent(Vm.Log[] memory logs) internal view returns (HedgeIntent memory h) {
        uint256 n;
        for (uint256 i; i < logs.length; ++i) {
            if (
                logs[i].emitter == address(curatedHook)
                    && logs[i].topics[0] == ICuratedEvents.HedgeIntentRaised.selector
            ) {
                h = abi.decode(logs[i].data, (HedgeIntent));
                ++n;
            }
        }
        assertEq(n, 1, "one HedgeIntentRaised");
    }
}
