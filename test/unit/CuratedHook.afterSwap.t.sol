// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm, VmSafe} from "forge-std/Vm.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {
    ALERT_ORACLE_AGE,
    ALERT_ORACLE_FAILED,
    ALERT_ORACLE_STALE,
    ALERT_POOL_ORACLE_DEVIATION,
    ALERT_RISK_FAILED,
    ALERT_TRIGGER_FAILED,
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    FEE_REASON_SURCHARGE_PAUSED,
    FEE_REASON_TRIGGER_FAILED,
    HedgeIntent,
    HookConfig,
    RISK_FLAG_HEDGE_NEEDED,
    RISK_FLAG_LEFT_RANGE,
    RiskUpdate,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {CuratedHookHarness} from "../utils/CuratedHookHarness.sol";
import {BeforeSwapTestBase} from "./CuratedHook.beforeSwap.t.sol";

/// @notice Shared helpers for the D4 tests: the hook is the harness (same code, extra pure views); swaps record
///         their logs, and the helpers read the hook's events from them.
abstract contract AfterSwapTestBase is BeforeSwapTestBase {
    using StateLibrary for IPoolManager;

    int256 internal constant HALF = type(int256).max / 2;
    int24 internal constant TL = -198_060;
    int24 internal constant TU = -194_700;

    CuratedHookHarness internal harness;

    struct Classified {
        bool found;
        bool zeroForOne;
        int128 amount0;
        int128 amount1;
        uint24 feePips;
        uint256 multiplierWad;
        bool flagged;
        uint256 oracleAge;
        uint8 reason;
    }

    function _setUpAfterSwap() internal {
        _setUpPool();
        harness = CuratedHookHarness(address(curatedHook));
        // Deviation alerts are tested on their own; elsewhere the bound is out of reach.
        HookConfig memory c = defaultHookConfig();
        c.maxPoolOracleDeviationBps = 10_000;
        curatedHook.setConfig(c);
        _coverageRiskHeadroom();
    }

    function _hookInitCode() internal view virtual override returns (bytes memory) {
        return abi.encodePacked(
            type(CuratedHookHarness).creationCode,
            abi.encode(
                manager,
                address(this),
                Currency.wrap(address(usdc)),
                IPriceOracle(address(oracle)),
                IToxicityTrigger(address(mockTrigger)),
                IRiskEngine(address(mockRisk)),
                defaultHookConfig()
            )
        );
    }

    function _amount(bool zeroForOne) internal pure returns (int256) {
        return zeroForOne ? -int256(ETH_IN) : -int256(USDC_IN);
    }

    /// @dev One swap with its logs recorded.
    function _swapLogs(bool zeroForOne) internal returns (Vm.Log[] memory logs, BalanceDelta delta) {
        vm.recordLogs();
        delta = swap(zeroForOne ? alice : bob, zeroForOne, _amount(zeroForOne));
        logs = vm.getRecordedLogs();
    }

    /// @dev The post-swap slot0 of a swap, without keeping it.
    function _peekSwap(bool zeroForOne) internal returns (BalanceDelta delta, uint160 sqrtAfter, int24 tickAfter) {
        uint256 snap = vm.snapshotState();
        delta = swap(zeroForOne ? alice : bob, zeroForOne, _amount(zeroForOne));
        (sqrtAfter, tickAfter,,) = manager.getSlot0(poolId);
        vm.revertToState(snap);
    }

    function _count(Vm.Log[] memory logs, bytes32 topic0) internal view returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(curatedHook) && logs[i].topics[0] == topic0) ++n;
        }
    }

    function _alert(Vm.Log[] memory logs, uint8 code) internal view returns (bool found, uint256 value) {
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (
                l.emitter == address(curatedHook) && l.topics[0] == ICuratedHook.Alert.selector
                    && l.topics[2] == bytes32(uint256(code))
            ) {
                assertEq(l.topics[1], PoolId.unwrap(poolId), "alert pool");
                assertFalse(found, "one alert per code");
                found = true;
                value = abi.decode(l.data, (uint256));
            }
        }
    }

    function _assertAlert(Vm.Log[] memory logs, uint8 code, uint256 value) internal view {
        (bool found, uint256 v) = _alert(logs, code);
        assertTrue(found, "alert missing");
        assertEq(v, value, "alert value");
    }

    function _assertNoAlert(Vm.Log[] memory logs, uint8 code) internal view {
        (bool found,) = _alert(logs, code);
        assertFalse(found, "unexpected alert");
    }

    function _classified(Vm.Log[] memory logs) internal view returns (Classified memory c) {
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (l.emitter == address(curatedHook) && l.topics[0] == ICuratedHook.SwapClassified.selector) {
                assertFalse(c.found, "one SwapClassified per swap");
                assertEq(l.topics[1], PoolId.unwrap(poolId));
                c.found = true;
                (c.zeroForOne, c.amount0, c.amount1, c.feePips, c.multiplierWad, c.flagged, c.oracleAge, c.reason) =
                    abi.decode(l.data, (bool, int128, int128, uint24, uint256, bool, uint256, uint8));
            }
        }
        assertTrue(c.found, "SwapClassified missing");
    }

    function _assertClassified(
        Vm.Log[] memory logs,
        BalanceDelta delta,
        bool zeroForOne,
        uint24 fee,
        uint256 m,
        uint256 age,
        uint8 reason
    ) internal view {
        Classified memory c = _classified(logs);
        assertEq(c.zeroForOne, zeroForOne, "zeroForOne");
        assertEq(c.amount0, delta.amount0(), "amount0");
        assertEq(c.amount1, delta.amount1(), "amount1");
        assertEq(c.feePips, fee, "fee");
        assertEq(c.multiplierWad, m, "multiplier");
        assertEq(c.flagged, m > 1e18, "flagged");
        assertEq(c.oracleAge, age, "oracleAge");
        assertEq(c.reason, reason, "reason");
    }

    function _update(int256 deltaBook, int256 hedge, int256 tl, int256 tu, uint256 flags)
        internal
        pure
        returns (RiskUpdate memory)
    {
        return RiskUpdate({
            deltaBook: deltaBook, hedgePosition: hedge, band: 0.5e18, tickLower: tl, tickUpper: tu, flags: flags
        });
    }

    /// @dev The test's own statement of `_validRiskUpdate` (kept independent of the hook's code).
    function _expectValid(RiskUpdate memory u) internal pure returns (bool) {
        bool deltas = u.deltaBook >= -HALF && u.deltaBook <= HALF && u.hedgePosition >= -HALF && u.hedgePosition <= HALF;
        bool ticks = u.tickLower >= TickMath.MIN_TICK && u.tickLower <= TickMath.MAX_TICK
            && u.tickUpper >= TickMath.MIN_TICK && u.tickUpper <= TickMath.MAX_TICK;
        bool range = u.flags & RISK_FLAG_LEFT_RANGE == 0 || u.tickLower < u.tickUpper;
        return deltas && ticks && range;
    }

    /// @dev Events for a RiskUpdate: valid → hedge iff HEDGE_NEEDED, range iff LEFT_RANGE, no RISK_FAILED; invalid →
    ///      RISK_FAILED only. SwapClassified in both cases.
    function _assertRiskEvents(Vm.Log[] memory logs, RiskUpdate memory u, bool valid, int24 tickAfter) internal view {
        _classified(logs);
        uint256 hedgeN = _count(logs, ICuratedEvents.HedgeIntentRaised.selector);
        uint256 rangeN = _count(logs, ICuratedHook.OutOfRange.selector);
        if (!valid) {
            _assertAlert(logs, ALERT_RISK_FAILED, 0);
            assertEq(hedgeN, 0, "no hedge event");
            assertEq(rangeN, 0, "no range event");
            return;
        }
        _assertNoAlert(logs, ALERT_RISK_FAILED);
        assertEq(hedgeN, u.flags & RISK_FLAG_HEDGE_NEEDED != 0 ? 1 : 0, "hedge event iff flag");
        assertEq(rangeN, u.flags & RISK_FLAG_LEFT_RANGE != 0 ? 1 : 0, "range event iff flag");
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (l.emitter != address(curatedHook)) continue;
            if (l.topics[0] == ICuratedEvents.HedgeIntentRaised.selector) {
                HedgeIntent memory h = abi.decode(l.data, (HedgeIntent));
                assertEq(h.deltaBook, u.deltaBook);
                assertEq(h.hedgePosition, u.hedgePosition);
                assertEq(h.gap, u.deltaBook + u.hedgePosition);
                assertEq(h.band, u.band);
                assertEq(h.timestamp, vm.getBlockTimestamp());
            } else if (l.topics[0] == ICuratedHook.OutOfRange.selector) {
                (int24 t, int24 lo, int24 hi) = abi.decode(l.data, (int24, int24, int24));
                assertEq(t, tickAfter);
                assertEq(int256(lo), u.tickLower);
                assertEq(int256(hi), u.tickUpper);
            }
        }
    }
}

/// @notice D4: afterSwap accounting with the mocks (ARCHITECTURE §4): SwapRecord to the RiskEngine, SwapClassified,
///         HedgeIntentRaised / OutOfRange from the RiskUpdate, alerts; fail-open on every RiskEngine failure.
contract CuratedHookAfterSwapTest is AfterSwapTestBase {
    using StateLibrary for IPoolManager;

    function setUp() public {
        _setUpAfterSwap();
    }

    // ================================================================== SwapRecord and SwapClassified

    /// @notice recordSwap receives exactly the swap's record: delta, pricing, oracle data and post-swap slot0.
    function test_recordSwap_receivesExactRecord() public {
        mockTrigger.setMultiplier(2e18);
        warpBy(7);
        (BalanceDelta delta, uint160 sqrtAfter, int24 tickAfter) = _peekSwap(true);
        SwapRecord memory r = SwapRecord({
            zeroForOne: true,
            amount0: delta.amount0(),
            amount1: delta.amount1(),
            feePips: 6000,
            multiplierWad: 2e18,
            flagged: true,
            oraclePrice: oracle.read().price,
            oracleAge: 7,
            sqrtPriceX96After: sqrtAfter,
            tickAfter: tickAfter,
            feeReason: FEE_REASON_SURCHARGED
        });
        vm.expectCall(address(mockRisk), abi.encodeCall(IRiskEngine.recordSwap, (r)), 1);
        swap(alice, true, -int256(ETH_IN));
        SwapRecord memory got = mockRisk.lastRecord();
        assertEq(keccak256(abi.encode(got)), keccak256(abi.encode(r)), "stored record");
    }

    /// @notice A failed oracle read: oraclePrice 0 and oracleAge type(uint256).max in the record and the event.
    function test_recordSwap_oracleFailed_maxAge() public {
        oracle.setMode(FailureModes.Mode.Revert);
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        SwapRecord memory got = mockRisk.lastRecord();
        assertEq(got.oraclePrice, 0);
        assertEq(got.oracleAge, type(uint256).max);
        assertEq(got.feeReason, FEE_REASON_ORACLE_FAILED);
        assertFalse(got.flagged);
        _assertClassified(logs, delta, true, 3000, 1e18, type(uint256).max, FEE_REASON_ORACLE_FAILED);
    }

    function test_classified_base_bothDirections() public {
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 3000, 1e18, 0, FEE_REASON_BASE);
        (logs, delta) = _swapLogs(false);
        _assertClassified(logs, delta, false, 3000, 1e18, 0, FEE_REASON_BASE);
    }

    function test_classified_surcharged_bothDirections() public {
        mockTrigger.setMultiplier(2e18);
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 6000, 2e18, 0, FEE_REASON_SURCHARGED);
        (logs, delta) = _swapLogs(false);
        _assertClassified(logs, delta, false, 6000, 2e18, 0, FEE_REASON_SURCHARGED);
    }

    /// @notice A discount (m < 1x) is not flagged.
    function test_classified_discount_notFlagged() public {
        mockTrigger.setMultiplier(0.9e18);
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 2700, 0.9e18, 0, FEE_REASON_BASE);
        assertFalse(mockRisk.lastRecord().flagged);
    }

    function test_classified_stale() public {
        mockTrigger.setMultiplier(2e18);
        warpBy(361);
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 3000, 1e18, 361, FEE_REASON_ORACLE_STALE);
        _assertAlert(logs, ALERT_ORACLE_STALE, 361);
        _assertNoAlert(logs, ALERT_ORACLE_AGE);
    }

    function test_classified_triggerFailed() public {
        mockTrigger.setMode(FailureModes.Mode.Revert);
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 3000, 1e18, 0, FEE_REASON_TRIGGER_FAILED);
        _assertAlert(logs, ALERT_TRIGGER_FAILED, 0);
        assertEq(mockRisk.lastRecord().feeReason, FEE_REASON_TRIGGER_FAILED);
    }

    function test_classified_paused() public {
        mockTrigger.setMultiplier(2e18);
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 3000, 1e18, 0, FEE_REASON_SURCHARGE_PAUSED);
    }

    // ================================================================== oracle alerts

    /// @notice age ≤ oracleAlertAge (330): no alert; 331: ORACLE_AGE; 360: ORACLE_AGE (not stale); 361: STALE only.
    function test_oracleAgeAlerts_boundaries() public {
        warpBy(330);
        (Vm.Log[] memory logs,) = _swapLogs(true);
        _assertNoAlert(logs, ALERT_ORACLE_AGE);
        _assertNoAlert(logs, ALERT_ORACLE_STALE);
        warpBy(1);
        (logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_ORACLE_AGE, 331);
        _assertNoAlert(logs, ALERT_ORACLE_STALE);
        warpBy(29);
        (logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_ORACLE_AGE, 360);
        _assertNoAlert(logs, ALERT_ORACLE_STALE);
        warpBy(1);
        (logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_ORACLE_STALE, 361);
        _assertNoAlert(logs, ALERT_ORACLE_AGE);
    }

    /// @notice A failed read: ORACLE_FAILED (value 0) only, no age or deviation alert, for every failure mode.
    function test_oracleFailedAlert_everyMode() public {
        HookConfig memory c = defaultHookConfig();
        c.maxPoolOracleDeviationBps = 0;
        curatedHook.setConfig(c);
        for (uint8 i = 1; i <= uint8(type(FailureModes.Mode).max); ++i) {
            oracle.setMode(FailureModes.Mode(i));
            (Vm.Log[] memory logs,) = _swapLogs(i % 2 == 0);
            _assertAlert(logs, ALERT_ORACLE_FAILED, 0);
            _assertNoAlert(logs, ALERT_ORACLE_AGE);
            _assertNoAlert(logs, ALERT_ORACLE_STALE);
            _assertNoAlert(logs, ALERT_POOL_ORACLE_DEVIATION);
        }
    }

    /// @notice Monitoring continues while paused: oracle and age alerts still fire.
    function test_alerts_whilePaused() public {
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        warpBy(331);
        (Vm.Log[] memory logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_ORACLE_AGE, 331);
        warpBy(30);
        (logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_ORACLE_STALE, 361);
        oracle.setMode(FailureModes.Mode.Revert);
        (logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_ORACLE_FAILED, 0);
        _assertNoAlert(logs, ALERT_TRIGGER_FAILED);
    }

    function test_noAlerts_onHealthySwap() public {
        mockTrigger.setMultiplier(2e18);
        (Vm.Log[] memory logs,) = _swapLogs(true);
        assertEq(_count(logs, ICuratedHook.Alert.selector), 0);
    }

    // ================================================================== pool / oracle deviation

    /// @notice Exact threshold on both sides, in a swap: bound = deviation → no alert; bound = deviation − 1 → alert
    ///         with the deviation (bps, rounded up) as value. Pool below the oracle (ETH sell) and above (ETH buy).
    function test_deviation_exactThreshold_bothSides() public {
        uint256 sqrtOracle = oracle.read().sqrtPriceX96;
        for (uint256 side; side < 2; ++side) {
            bool zeroForOne = side == 0;
            (, uint160 sqrtAfter,) = _peekSwap(zeroForOne);
            if (zeroForOne) assertLt(sqrtAfter, sqrtOracle, "pool below oracle");
            else assertGt(sqrtAfter, sqrtOracle, "pool above oracle");
            uint256 dev = harness.deviationBps(sqrtAfter, sqrtOracle);
            assertGt(dev, 1);

            HookConfig memory c = defaultHookConfig();
            c.maxPoolOracleDeviationBps = dev;
            curatedHook.setConfig(c);
            uint256 snap = vm.snapshotState();
            (Vm.Log[] memory logs,) = _swapLogs(zeroForOne);
            _assertNoAlert(logs, ALERT_POOL_ORACLE_DEVIATION);
            vm.revertToState(snap);

            c.maxPoolOracleDeviationBps = dev - 1;
            curatedHook.setConfig(c);
            snap = vm.snapshotState();
            (logs,) = _swapLogs(zeroForOne);
            _assertAlert(logs, ALERT_POOL_ORACLE_DEVIATION, dev);
            vm.revertToState(snap);
        }
    }

    /// @notice The deviation uses the post-swap pool price (the state LPs are left with) and still applies when the
    ///         oracle is stale (the read is valid, only old).
    function test_deviation_postSwapPrice_andStale() public {
        HookConfig memory c = defaultHookConfig();
        c.maxPoolOracleDeviationBps = 10;
        curatedHook.setConfig(c);
        (, uint160 sqrtAfter,) = _peekSwap(true);
        uint256 expected = harness.deviationBps(sqrtAfter, oracle.read().sqrtPriceX96);
        assertGt(expected, 10);
        warpBy(361);
        (Vm.Log[] memory logs,) = _swapLogs(true);
        _assertAlert(logs, ALERT_POOL_ORACLE_DEVIATION, expected);
        _assertAlert(logs, ALERT_ORACLE_STALE, 361);
    }

    /// @notice Exact values of the conversion: sqrt ratio 1.01 → (1.01² − 1) = 201 bps; 0.99 → 199 bps; equal → 0.
    function test_deviationBps_exactValues() public view {
        uint160 x = uint160(1 << 96);
        assertEq(harness.deviationBps(101 * x, 100 * uint256(x)), 201, "above");
        assertEq(harness.deviationBps(99 * x, 100 * uint256(x)), 199, "below");
        assertEq(harness.deviationBps(100 * x, 100 * uint256(x)), 0, "equal");
        // Rounding is up: one wei of sqrt difference is a non-zero deviation.
        assertEq(harness.deviationBps(100 * x + 1, 100 * uint256(x)), 1);
        assertEq(harness.deviationBps(100 * x - 1, 100 * uint256(x)), 1);
    }

    /// @notice Extremes: a sqrt ratio ≥ 1e18 + 1 saturates; the pool at 0 vs the oracle → 10,000 bps (−100%).
    function test_deviationBps_extremes() public view {
        assertEq(harness.deviationBps(type(uint160).max, 1), type(uint256).max, "saturated");
        assertEq(harness.deviationBps(uint160(1e18 + 1), 1), type(uint256).max, "s = 1e36 saturates");
        assertEq(harness.deviationBps(uint160(1e18), 1), 1e40 - 1e4, "s just below: (1e72 - 1e36) / 1e18 / 1e14");
        assertEq(harness.deviationBps(0, type(uint256).max), 10_000, "pool at zero");
        assertEq(harness.deviationBps(TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1), 10_000);
    }

    /// @notice Never reverts on any full-width input; below the oracle it is at most 10,000 bps.
    function testFuzz_deviationBps_neverReverts(uint160 sqrtPool, uint256 sqrtOracle) public view {
        sqrtOracle = bound(sqrtOracle, 1, type(uint256).max);
        uint256 dev = harness.deviationBps(sqrtPool, sqrtOracle);
        if (sqrtPool < sqrtOracle) assertLe(dev, 10_000);
        if (sqrtPool == sqrtOracle) assertEq(dev, 0);
    }

    // ================================================================== RiskEngine result

    function test_hedgeIntentRaised_onlyWithFlag() public {
        RiskUpdate memory u = _update(3e18, -1e18, TL, TU, RISK_FLAG_HEDGE_NEEDED);
        mockRisk.setNextUpdate(u);
        vm.expectEmit(address(curatedHook));
        emit ICuratedEvents.HedgeIntentRaised(HedgeIntent({
                deltaBook: 3e18, hedgePosition: -1e18, gap: 2e18, band: 0.5e18, timestamp: NOW
            }));
        (Vm.Log[] memory logs,) = _swapLogs(true);
        _assertRiskEvents(logs, u, true, 0);

        u.flags = 0;
        mockRisk.setNextUpdate(u);
        (logs,) = _swapLogs(true);
        assertEq(_count(logs, ICuratedEvents.HedgeIntentRaised.selector), 0);
    }

    function test_outOfRange_onlyWithFlag() public {
        RiskUpdate memory u = _update(0, 0, TL, TU, RISK_FLAG_LEFT_RANGE);
        mockRisk.setNextUpdate(u);
        (,, int24 tickAfter) = _peekSwap(true);
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.OutOfRange(poolId, tickAfter, TL, TU);
        (Vm.Log[] memory logs,) = _swapLogs(true);
        _assertRiskEvents(logs, u, true, tickAfter);

        u.flags = RISK_FLAG_HEDGE_NEEDED | RISK_FLAG_LEFT_RANGE | (1 << 200); // unknown bits are ignored
        mockRisk.setNextUpdate(u);
        (,, tickAfter) = _peekSwap(false);
        (logs,) = _swapLogs(false);
        _assertRiskEvents(logs, u, true, tickAfter);
    }

    /// @notice Every FailureModes mode on the RiskEngine → RISK_FAILED, no hedge or range events, the swap succeeds and
    ///         SwapClassified is intact.
    function test_riskFailureModes_failOpen() public {
        mockTrigger.setMultiplier(2e18);
        mockRisk.setNextUpdate(_update(3e18, -1e18, TL, TU, RISK_FLAG_HEDGE_NEEDED | RISK_FLAG_LEFT_RANGE));
        for (uint8 i = 1; i <= uint8(type(FailureModes.Mode).max); ++i) {
            mockRisk.setMode(FailureModes.Mode(i));
            (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
            _assertClassified(logs, delta, true, 6000, 2e18, 0, FEE_REASON_SURCHARGED);
            _assertAlert(logs, ALERT_RISK_FAILED, 0);
            assertEq(_count(logs, ICuratedEvents.HedgeIntentRaised.selector), 0);
            assertEq(_count(logs, ICuratedHook.OutOfRange.selector), 0);
        }
    }

    function test_noCodeRiskEngine_failOpen() public {
        vm.etch(address(mockRisk), ""); // the setter refuses no-code targets (D5); code can still disappear later
        (Vm.Log[] memory logs, BalanceDelta delta) = _swapLogs(true);
        _assertClassified(logs, delta, true, 3000, 1e18, 0, FEE_REASON_BASE);
        _assertAlert(logs, ALERT_RISK_FAILED, 0);
    }

    /// @notice Boundary values of `_validRiskUpdate`, each with both flags set: ±int256.max/2 valid, one beyond
    ///         invalid (also int256.min); MIN/MAX_TICK valid, one beyond invalid; tickLower == tickUpper or reversed
    ///         invalid with LEFT_RANGE, valid without it.
    function test_invalidRiskUpdate_boundaries() public {
        uint256 both = RISK_FLAG_HEDGE_NEEDED | RISK_FLAG_LEFT_RANGE;
        int256 minT = TickMath.MIN_TICK;
        int256 maxT = TickMath.MAX_TICK;
        RiskUpdate[] memory us = new RiskUpdate[](18);
        us[0] = _update(HALF, HALF, TL, TU, both);
        us[1] = _update(-HALF, -HALF, TL, TU, both);
        us[2] = _update(HALF + 1, 0, TL, TU, both);
        us[3] = _update(-HALF - 1, 0, TL, TU, both);
        us[4] = _update(0, HALF + 1, TL, TU, both);
        us[5] = _update(0, -HALF - 1, TL, TU, both);
        us[6] = _update(type(int256).min, 0, TL, TU, both);
        us[7] = _update(type(int256).max, type(int256).max, TL, TU, both);
        us[8] = _update(0, 0, minT, maxT, both);
        us[9] = _update(0, 0, minT - 1, maxT, both);
        us[10] = _update(0, 0, minT, maxT + 1, both);
        us[11] = _update(0, 0, maxT + 1, maxT + 2, RISK_FLAG_HEDGE_NEEDED);
        us[12] = _update(0, 0, TL, TL, both);
        us[13] = _update(0, 0, TL, TL, RISK_FLAG_HEDGE_NEEDED);
        us[14] = _update(0, 0, TU, TL, both);
        us[15] = _update(0, 0, 0, 0, 0); // the RiskEngine's answer with no position
        us[16] = _update(0, 0, type(int256).min, 0, 0);
        us[17] = _update(0, 0, minT - 1, minT - 1, 0);
        bool[18] memory valid = [
            true,
            true,
            false,
            false,
            false,
            false,
            false,
            false,
            true,
            false,
            false,
            false,
            false,
            true,
            false,
            true,
            false,
            false
        ];
        for (uint256 i; i < us.length; ++i) {
            assertEq(_expectValid(us[i]), valid[i], "test predicate");
            assertEq(harness.validRiskUpdate(us[i]), valid[i], "hook predicate");
            mockRisk.setNextUpdate(us[i]);
            (,, int24 tickAfter) = _peekSwap(true);
            (Vm.Log[] memory logs,) = _swapLogs(true);
            _assertRiskEvents(logs, us[i], valid[i], tickAfter);
        }
    }

    // ================================================================== gas starvation (T22)

    /// @notice Too little gas to forward the riskGas cap: the swap reverts SafeCall__InsufficientGas, wrapped by v4
    ///         as an afterSwap failure (the riskGas cap exceeds the oracle cap, so a gas limit exists that passes
    ///         beforeSwap and fails afterSwap); with enough gas the same swap succeeds.
    function test_afterSwap_insufficientGas_reverts() public {
        uint256 r = curatedHook.config().riskGas;
        _assertInsufficientGasThenOk(IHooks.afterSwap.selector, r, r);
    }

    // ================================================================== coverage-build headroom (regression)

    /// @notice Regression (integrator, 2026-12-04): under `forge coverage` (unoptimized + instrumented) the mock
    ///         recordSwap of the second swap below cost 84,044 > the fixture riskGas 65,000, so 15 afterSwap /
    ///         transient / RiskEngine tests saw an unexpected RISK_FAILED alert; `forge test` passed. The fixture
    ///         raises riskGas under coverage only (`_coverageRiskHeadroom`). Checks: setUp applied the right cap for
    ///         this context; the forced cap keeps every other config field (slot C layout); and the failing
    ///         sequence (unflagged ETH sell, then flagged ETH buy) records both swaps without RISK_FAILED.
    function test_regression_coverageCaps_20261204() public {
        uint256 expected = vm.isContext(VmSafe.ForgeContext.Coverage) ? COVERAGE_RISK_GAS : defaultHookConfig().riskGas;
        assertEq(curatedHook.config().riskGas, expected, "setUp cap for this context");

        _forceRiskGas(COVERAGE_RISK_GAS);
        assertEq(curatedHook.config().riskGas, COVERAGE_RISK_GAS);
        HookConfig memory c = curatedHook.config();
        assertGt(
            curatedHook.integratorMargin(c.oracleGas, c.triggerGas, c.riskGas),
            curatedHook.MAX_INTEGRATOR_MARGIN(),
            "setConfig could not accept this cap"
        );

        uint256 before = mockRisk.riskState().swapCount;
        (Vm.Log[] memory logs,) = _swapLogs(true);
        _assertNoAlert(logs, ALERT_RISK_FAILED);
        mockTrigger.setMultiplier(2e18);
        (logs,) = _swapLogs(false);
        _assertNoAlert(logs, ALERT_RISK_FAILED);
        assertEq(mockRisk.riskState().swapCount, before + 2, "both swaps recorded");
    }
}
