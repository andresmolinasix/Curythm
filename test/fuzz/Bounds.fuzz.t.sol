// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {CounterMoveDiscount} from "../../src/CounterMoveDiscount.sol";
import {GapTrigger} from "../../src/GapTrigger.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {RiskEngine} from "../../src/RiskEngine.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";

import {GovernanceFixtures} from "../utils/GovernanceFixtures.sol";

/// @notice F2 / T9 `testFuzz_boundsEnforced`: every bounded setter on main, executed **through the timelock**
///         (schedule → 48 h → execute), applies in-range values and reverts out-of-range ones with the setter's own
///         error. A reverted operation changes nothing and stays Ready (re-executing it can never succeed while the
///         value is out of range). Being the admin does not widen any bound.
/// @dev Fuzz inputs are bounded to a window around each range so both sides are hit on most runs. D5's hook bounds
///      (baseFee immutable, gas caps and integrator margin, `maxOracleAge` ≤ 900 s, pool/oracle deviation) are
///      fuzzed one at a time below, the others held at valid values (F2b).
contract BoundsFuzzTest is GovernanceFixtures {
    uint256 internal constant WAD = 1e18;

    function setUp() public {
        deployGovernance();
    }

    // ================================================================== PriceOracle

    /// @notice M = 3: quorum must be a majority, M/2 < q ≤ M → q ∈ {2, 3}.
    function testFuzz_boundsEnforced_oracle_setQuorum(uint256 q) public {
        q = bound(q, 0, 8);
        _check(address(priceOracle), abi.encodeCall(PriceOracle.setQuorum, (q)), q == 2 || q == 3, _oracleOob());
        if (q == 2 || q == 3) assertEq(priceOracle.quorum(), q);
        else assertEq(priceOracle.quorum(), 2);
    }

    function testFuzz_boundsEnforced_oracle_setMaxChangeBps(uint256 v) public {
        v = bound(v, 0, 20_000);
        bool ok = v >= 10 && v <= 10_000;
        _check(address(priceOracle), abi.encodeCall(PriceOracle.setMaxChangeBps, (v)), ok, _oracleOob());
        assertEq(priceOracle.maxChangeBps(), ok ? v : 150);
    }

    function testFuzz_boundsEnforced_oracle_setMaxFutureDrift(uint256 v) public {
        v = bound(v, 0, 20);
        bool ok = v <= 5;
        _check(address(priceOracle), abi.encodeCall(PriceOracle.setMaxFutureDrift, (v)), ok, _oracleOob());
        assertEq(priceOracle.maxFutureDrift(), ok ? v : 1);
    }

    function testFuzz_boundsEnforced_oracle_setMaxUpdateAge(uint256 v) public {
        v = bound(v, 0, 600);
        bool ok = v >= 10 && v <= 300;
        _check(address(priceOracle), abi.encodeCall(PriceOracle.setMaxUpdateAge, (v)), ok, _oracleOob());
        assertEq(priceOracle.maxUpdateAge(), ok ? v : 60);
    }

    function testFuzz_boundsEnforced_oracle_setRecoveryRateBps(uint256 v) public {
        v = bound(v, 0, 200);
        bool ok = v >= 1 && v <= 100;
        _check(address(priceOracle), abi.encodeCall(PriceOracle.setRecoveryRateBps, (v)), ok, _oracleOob());
        assertEq(priceOracle.recoveryRateBps(), ok ? v : 5);
    }

    // ================================================================== TimeWindowTrigger

    function testFuzz_boundsEnforced_timeWindow_setWindow(uint256 w) public {
        w = bound(w, 0, 30);
        bool ok = w == 1 || w == 2 || w == 5 || w == 12;
        _check(
            address(twTrigger),
            abi.encodeCall(TimeWindowTrigger.setWindow, (w)),
            ok,
            abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidWindow.selector, w)
        );
        assertEq(twTrigger.window(), ok ? w : 12);
    }

    function testFuzz_boundsEnforced_timeWindow_setMoveBps(uint256 m) public {
        m = bound(m, 0, 100);
        bool ok = m >= 1 && m <= 50;
        _check(
            address(twTrigger),
            abi.encodeCall(TimeWindowTrigger.setMoveBps, (m)),
            ok,
            abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMoveBps.selector, m)
        );
        assertEq(twTrigger.moveBps(), ok ? m : 5);
    }

    function testFuzz_boundsEnforced_timeWindow_setMultiplier(uint256 k) public {
        k = bound(k, 0, 4 * WAD);
        bool ok = k >= WAD && k <= 2 * WAD;
        _check(
            address(twTrigger),
            abi.encodeCall(TimeWindowTrigger.setMultiplier, (k)),
            ok,
            abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMultiplier.selector, k)
        );
        assertEq(twTrigger.kWad(), ok ? k : 2 * WAD);
    }

    // ================================================================== GapTrigger

    function testFuzz_boundsEnforced_gap_setDelta(int256 d) public {
        d = bound(d, -3_000, 4_000);
        bool ok = d >= -1_000 && d <= 2_000;
        _check(
            address(gapTrigger),
            abi.encodeCall(GapTrigger.setDelta, (d)),
            ok,
            abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidDelta.selector, d)
        );
        assertEq(gapTrigger.deltaPips(), ok ? d : int256(0));
    }

    function testFuzz_boundsEnforced_gap_setMultiplier(uint256 k) public {
        k = bound(k, 0, 4 * WAD);
        bool ok = k >= WAD && k <= 2 * WAD;
        _check(
            address(gapTrigger),
            abi.encodeCall(GapTrigger.setMultiplier, (k)),
            ok,
            abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidMultiplier.selector, k)
        );
        assertEq(gapTrigger.kWad(), ok ? k : 2 * WAD);
    }

    // ================================================================== CounterMoveDiscount

    function testFuzz_boundsEnforced_counterMove_setWindow(uint256 w) public {
        w = bound(w, 0, 30);
        bool ok = w == 1 || w == 2 || w == 5 || w == 12;
        _check(
            address(cmTrigger),
            abi.encodeCall(CounterMoveDiscount.setWindow, (w)),
            ok,
            abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidWindow.selector, w)
        );
        assertEq(cmTrigger.window(), ok ? w : 12);
    }

    function testFuzz_boundsEnforced_counterMove_setMoveBps(uint256 m) public {
        m = bound(m, 0, 100);
        bool ok = m >= 1 && m <= 50;
        _check(
            address(cmTrigger),
            abi.encodeCall(CounterMoveDiscount.setMoveBps, (m)),
            ok,
            abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidMoveBps.selector, m)
        );
        assertEq(cmTrigger.moveBps(), ok ? m : 5);
    }

    function testFuzz_boundsEnforced_counterMove_setDiscount(uint256 disc) public {
        disc = bound(disc, 0, 2 * WAD);
        bool ok = disc >= 0.8e18 && disc <= WAD;
        _check(
            address(cmTrigger),
            abi.encodeCall(CounterMoveDiscount.setDiscount, (disc)),
            ok,
            abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidDiscount.selector, disc)
        );
        assertEq(cmTrigger.discountWad(), ok ? disc : WAD);
    }

    // ================================================================== CompositeTrigger (checks in source order)

    function testFuzz_boundsEnforced_composite_setTimeWindowRule(bool on, uint256 w, uint256 m, uint256 k) public {
        w = bound(w, 0, 30);
        m = bound(m, 0, 100);
        k = bound(k, 0, 4 * WAD);
        bytes memory err;
        if (!(w == 1 || w == 2 || w == 5 || w == 12)) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidWindow.selector, w);
        } else if (m < 1 || m > 50) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMoveBps.selector, m);
        } else if (k < WAD || k > 2 * WAD) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMultiplier.selector, k);
        }
        _check(
            address(compTrigger),
            abi.encodeCall(CompositeTrigger.setTimeWindowRule, (on, w, m, k)),
            err.length == 0,
            err
        );
        (bool en, uint256 w2, uint256 m2, uint256 k2) = compTrigger.timeWindowRule();
        if (err.length == 0) {
            assertEq(abi.encode(en, w2, m2, k2), abi.encode(on, w, m, k));
        } else {
            assertEq(abi.encode(en, w2, m2, k2), abi.encode(true, uint256(12), uint256(5), 2 * WAD));
        }
    }

    function testFuzz_boundsEnforced_composite_setGapRule(bool on, int256 d, uint256 k) public {
        d = bound(d, -3_000, 4_000);
        k = bound(k, 0, 4 * WAD);
        bytes memory err;
        if (d < -1_000 || d > 2_000) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDelta.selector, d);
        } else if (k < WAD || k > 2 * WAD) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMultiplier.selector, k);
        }
        _check(address(compTrigger), abi.encodeCall(CompositeTrigger.setGapRule, (on, d, k)), err.length == 0, err);
        (bool en, int256 d2, uint256 k2) = compTrigger.gapRule();
        if (err.length == 0) assertEq(abi.encode(en, d2, k2), abi.encode(on, d, k));
        else assertEq(abi.encode(en, d2, k2), abi.encode(false, int256(0), 2 * WAD));
    }

    function testFuzz_boundsEnforced_composite_setCounterMoveRule(bool on, uint256 w, uint256 m, uint256 disc) public {
        w = bound(w, 0, 30);
        m = bound(m, 0, 100);
        disc = bound(disc, 0, 2 * WAD);
        bytes memory err;
        if (!(w == 1 || w == 2 || w == 5 || w == 12)) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidWindow.selector, w);
        } else if (m < 1 || m > 50) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMoveBps.selector, m);
        } else if (disc < 0.8e18 || disc > WAD) {
            err = abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDiscount.selector, disc);
        }
        _check(
            address(compTrigger),
            abi.encodeCall(CompositeTrigger.setCounterMoveRule, (on, w, m, disc)),
            err.length == 0,
            err
        );
    }

    // ================================================================== RiskEngine

    function testFuzz_boundsEnforced_risk_setHedgeBand(uint256 b) public {
        b = bound(b, 0, 2 * WAD);
        bool ok = b >= 0.5e18 && b <= WAD;
        _check(
            address(riskEngine),
            abi.encodeCall(RiskEngine.setHedgeBand, (b)),
            ok,
            abi.encodeWithSelector(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector)
        );
        assertEq(riskEngine.bandEthPer10kWad(), ok ? b : 0.5e18);
    }

    /// @notice Bound: 0 < oracleAlertAge < hook.config().maxOracleAge (360 s) once bound.
    function testFuzz_boundsEnforced_risk_setOracleAlertAge(uint256 a) public {
        a = bound(a, 0, 1_000);
        bool ok = a >= 1 && a < 360;
        _check(
            address(riskEngine),
            abi.encodeCall(RiskEngine.setOracleAlertAge, (a)),
            ok,
            abi.encodeWithSelector(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector)
        );
        assertEq(riskEngine.oracleAlertAge(), ok ? a : 330);
    }

    // ================================================================== CuratedHook

    function testFuzz_boundsEnforced_hook_setMaxMultiplier(uint256 k) public {
        k = bound(k, 0, 4 * WAD);
        bool ok = k >= WAD && k <= 2 * WAD;
        _check(
            address(curatedHook),
            abi.encodeCall(ICuratedHook.setMaxMultiplier, (k)),
            ok,
            abi.encodeWithSelector(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector)
        );
        assertEq(curatedHook.config().maxMultiplierWad, ok ? k : 2 * WAD);
    }

    /// @notice The checks on main: minFee ≤ baseFee ≤ maxFee ≤ 1,000,000, k ∈ [1e18, 2e18], oracleAlertAge <
    ///         maxOracleAge. Gas caps fixed at the budget caps and maxOracleAge ≤ 900 s, and baseFee pinned to the
    ///         deployed value (D5 makes it immutable), so every "valid" case stays valid under D5's added bounds.
    ///         `baseFee` is kept as an argument so recorded counterexamples replay with the same argument list.
    function testFuzz_boundsEnforced_hook_setConfig(
        uint24 baseFee,
        uint24 minFee,
        uint24 maxFee,
        uint256 k,
        uint256 alertAge,
        uint256 maxAge
    ) public {
        HookConfig memory c = budgetHookConfig();
        baseFee; // pinned: D5 makes baseFee immutable (regression 2026-12-03)
        c.baseFee = curatedHook.config().baseFee;
        c.minFee = uint24(bound(minFee, 0, 2 * uint256(c.baseFee)));
        c.maxFee = uint24(bound(maxFee, 0, 1_100_000));
        c.maxMultiplierWad = bound(k, 0, 4 * WAD);
        c.oracleAlertAge = bound(alertAge, 0, 900);
        c.maxOracleAge = bound(maxAge, 1, 900);
        bool ok = c.minFee <= c.baseFee && c.baseFee <= c.maxFee && c.maxFee <= 1_000_000 && c.maxMultiplierWad >= WAD
            && c.maxMultiplierWad <= 2 * WAD && c.oracleAlertAge < c.maxOracleAge;
        HookConfig memory before = curatedHook.config();
        _check(
            address(curatedHook),
            abi.encodeCall(ICuratedHook.setConfig, (c)),
            ok,
            abi.encodeWithSelector(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector)
        );
        assertEq(abi.encode(curatedHook.config()), abi.encode(ok ? c : before));
    }

    /// @notice Regression (lane D, 2026-12-03): the D5 counterexample args=[0, 0, 0, k, 0, 1] counted
    ///         min = base = max = 0 as valid. With baseFee pinned it is base 3000 > max 0: invalid, both on main and
    ///         after D5.
    function test_regression_setConfig_counterexample_20261203() public {
        testFuzz_boundsEnforced_hook_setConfig(0, 0, 0, 1.5e18, 0, 1);
    }

    /// @notice Regression (lane D, 2026-12-03): after D5 a setConfig that changes baseFee reverts
    ///         CuratedHook__ParameterOutOfBounds even when min ≤ base ≤ max holds (un-skipped in F2b).
    function test_regression_setConfig_baseFeeImmutable_20261203() public {
        HookConfig memory c = budgetHookConfig();
        HookConfig memory before = curatedHook.config();
        c.baseFee = before.baseFee + 1;
        c.minFee = 0;
        c.maxFee = 1_000_000;
        _check(
            address(curatedHook),
            abi.encodeCall(ICuratedHook.setConfig, (c)),
            false,
            abi.encodeWithSelector(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector)
        );
        assertEq(abi.encode(curatedHook.config()), abi.encode(before));
    }

    /// @notice D5 (F2b): maxOracleAge ≤ MAX_MAX_ORACLE_AGE (900 s), and oracleAlertAge < maxOracleAge.
    function testFuzz_boundsEnforced_hook_setConfig_maxOracleAge(uint256 alertAge, uint256 maxAge) public {
        HookConfig memory c = budgetHookConfig();
        c.oracleAlertAge = bound(alertAge, 0, 1000);
        c.maxOracleAge = bound(maxAge, 0, 1100);
        bool ok = c.oracleAlertAge < c.maxOracleAge && c.maxOracleAge <= curatedHook.MAX_MAX_ORACLE_AGE();
        _checkHookConfig(c, ok);
    }

    /// @notice D5 (F2b): maxPoolOracleDeviationBps ≤ MAX_DEVIATION_BPS (10,000).
    function testFuzz_boundsEnforced_hook_setConfig_deviation(uint256 bps) public {
        HookConfig memory c = budgetHookConfig();
        c.maxPoolOracleDeviationBps = bound(bps, 0, 20_000);
        _checkHookConfig(c, c.maxPoolOracleDeviationBps <= curatedHook.MAX_DEVIATION_BPS());
    }

    /// @notice D5 (F2b): each gas cap in [1, 2^24) and integratorMargin(caps) ≤ MAX_INTEGRATOR_MARGIN (120k), the
    ///         binding bound. Caps are drawn up to 2^24 + a bit so the per-cap bound is hit too.
    function testFuzz_boundsEnforced_hook_setConfig_gasCaps(uint256 o, uint256 t, uint256 k) public {
        HookConfig memory c = budgetHookConfig();
        c.oracleGas = bound(o, 0, 60_000);
        c.triggerGas = bound(t, 0, 60_000);
        c.riskGas = bound(k, 0, uint256(type(uint24).max) + 10);
        if (k % 4 != 0) c.riskGas = bound(k, 0, 60_000); // mostly near the margin bound
        bool capsOk = c.oracleGas != 0 && c.triggerGas != 0 && c.riskGas != 0 && c.riskGas <= type(uint24).max;
        bool ok = capsOk
            && curatedHook.integratorMargin(c.oracleGas, c.triggerGas, c.riskGas) <= curatedHook.MAX_INTEGRATOR_MARGIN();
        _checkHookConfig(c, ok);
    }

    function _checkHookConfig(HookConfig memory c, bool ok) internal {
        HookConfig memory before = curatedHook.config();
        _check(
            address(curatedHook),
            abi.encodeCall(ICuratedHook.setConfig, (c)),
            ok,
            abi.encodeWithSelector(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector)
        );
        assertEq(abi.encode(curatedHook.config()), abi.encode(ok ? c : before));
    }

    // ================================================================== helper

    /// @dev Run `data` on `target` through the timelock. Valid: applied, op Done. Invalid: reverts with exactly `err`,
    ///      op stays Ready (and executing it again still reverts).
    function _check(address target, bytes memory data, bool valid, bytes memory err) internal {
        if (valid) {
            Op memory op = tlRun(target, data);
            assertTrue(tl.isOperationDone(op.id));
        } else {
            Op memory op = tlRunExpectRevert(target, data, err);
            assertTrue(tl.isOperationReady(op.id), "reverted op stays Ready");
            vm.expectRevert(err);
            tlExecute(op);
        }
    }

    function _oracleOob() internal pure returns (bytes memory) {
        return abi.encodeWithSelector(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
    }
}
