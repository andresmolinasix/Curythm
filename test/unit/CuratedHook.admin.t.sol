// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";
import {FeeClamp} from "../../src/libraries/FeeClamp.sol";

import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";
import {MockToxicityTrigger} from "../mocks/MockToxicityTrigger.sol";
import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";
import {GasBudget} from "../utils/GasBudget.sol";

/// @notice D1: strategy registration and the setters' access control, events and guardian rules (ICuratedHook).
///         D5: every config bound at its edge (±1), the integrator-margin bound, code at call-out targets, the
///         Guardian relax rule (F1 H-a), and the packed-storage round trip.
contract CuratedHookAdminTest is CuratedHookFixtures {
    bytes32 internal adminRole;

    function setUp() public {
        deployCuratedHookStack();
        adminRole = curatedHook.DEFAULT_ADMIN_ROLE();
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, guardian);
    }

    // ================================================================== registerStrategyManager

    function test_registerStrategyManager() public {
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.StrategyManagerRegistered(address(strategy));
        curatedHook.registerStrategyManager(address(strategy));
        assertEq(curatedHook.strategyManager(), address(strategy));
    }

    function test_registerStrategyManager_onlyAdmin() public {
        _expectUnauthorized(alice, adminRole);
        vm.prank(alice);
        curatedHook.registerStrategyManager(address(strategy));
    }

    function test_registerStrategyManager_zero_reverts() public {
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.registerStrategyManager(address(0));
    }

    function test_registerStrategyManager_once() public {
        curatedHook.registerStrategyManager(address(strategy));
        vm.expectRevert(ICuratedHook.CuratedHook__StrategyAlreadyRegistered.selector);
        curatedHook.registerStrategyManager(makeAddr("other"));
    }

    /// @notice "Before pool initialization": init needs a registered strategy, so after init registration always
    ///         hits the once-only check.
    function test_registerStrategyManager_afterInit_reverts() public {
        curatedHook.registerStrategyManager(address(strategy));
        initEthUsdcPool(hook, startPrice());
        vm.expectRevert(ICuratedHook.CuratedHook__StrategyAlreadyRegistered.selector);
        curatedHook.registerStrategyManager(makeAddr("other"));
    }

    // ================================================================== call-out targets

    function test_setOracle_setTrigger_setRiskEngine() public {
        address o = address(new MockPriceOracle());
        address t = address(new MockToxicityTrigger());
        address r = address(new MockRiskEngine());

        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.OracleSet(o);
        curatedHook.setOracle(IPriceOracle(o));
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.TriggerSet(t);
        curatedHook.setTrigger(IToxicityTrigger(t));
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.RiskEngineSet(r);
        curatedHook.setRiskEngine(IRiskEngine(r));

        assertEq(address(curatedHook.oracle()), o);
        assertEq(address(curatedHook.trigger()), t);
        assertEq(address(curatedHook.riskEngine()), r);
    }

    function test_targetSetters_onlyAdmin() public {
        address[2] memory callers = [alice, guardian];
        for (uint256 i; i < callers.length; ++i) {
            vm.startPrank(callers[i]);
            _expectUnauthorized(callers[i], adminRole);
            curatedHook.setOracle(IPriceOracle(address(1)));
            _expectUnauthorized(callers[i], adminRole);
            curatedHook.setTrigger(IToxicityTrigger(address(1)));
            _expectUnauthorized(callers[i], adminRole);
            curatedHook.setRiskEngine(IRiskEngine(address(1)));
            _expectUnauthorized(callers[i], adminRole);
            curatedHook.setConfig(defaultHookConfig());
            vm.stopPrank();
        }
    }

    function test_targetSetters_zero_reverts() public {
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setOracle(IPriceOracle(address(0)));
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setTrigger(IToxicityTrigger(address(0)));
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setRiskEngine(IRiskEngine(address(0)));
    }

    /// @notice Owner (2026-12-03): each target setter rejects an EOA and any other non-zero address without code,
    ///         and leaves the current target in place.
    function test_targetSetters_rejectNoCode() public {
        address eoa = makeAddr("eoa");
        vm.deal(eoa, 1 ether);
        address[2] memory noCode = [eoa, address(0xdead)];
        for (uint256 i; i < noCode.length; ++i) {
            address a = noCode[i];
            vm.expectRevert(abi.encodeWithSelector(CuratedHook.CuratedHook__NoCode.selector, a));
            curatedHook.setOracle(IPriceOracle(a));
            vm.expectRevert(abi.encodeWithSelector(CuratedHook.CuratedHook__NoCode.selector, a));
            curatedHook.setTrigger(IToxicityTrigger(a));
            vm.expectRevert(abi.encodeWithSelector(CuratedHook.CuratedHook__NoCode.selector, a));
            curatedHook.setRiskEngine(IRiskEngine(a));
        }
        assertEq(address(curatedHook.oracle()), address(oracle));
        assertEq(address(curatedHook.trigger()), address(mockTrigger));
        assertEq(address(curatedHook.riskEngine()), address(mockRisk));
    }

    function testFuzz_targetSetters_rejectNoCode(address a) public {
        vm.assume(a != address(0) && a.code.length == 0);
        vm.expectRevert(abi.encodeWithSelector(CuratedHook.CuratedHook__NoCode.selector, a));
        curatedHook.setOracle(IPriceOracle(a));
        vm.expectRevert(abi.encodeWithSelector(CuratedHook.CuratedHook__NoCode.selector, a));
        curatedHook.setTrigger(IToxicityTrigger(a));
        vm.expectRevert(abi.encodeWithSelector(CuratedHook.CuratedHook__NoCode.selector, a));
        curatedHook.setRiskEngine(IRiskEngine(a));
    }

    // ================================================================== setConfig

    function test_setConfig() public {
        HookConfig memory c = defaultHookConfig();
        c.maxFee = 9000;
        c.oracleAlertAge = 300;
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.ConfigSet(c);
        curatedHook.setConfig(c);
        assertEq(abi.encode(curatedHook.config()), abi.encode(c));
    }

    function test_setConfig_rejectsInvalid() public {
        HookConfig[5] memory bad;
        for (uint256 i; i < bad.length; ++i) {
            bad[i] = defaultHookConfig();
        }
        bad[0].minFee = bad[0].baseFee + 1; // minFee > baseFee
        bad[1].maxFee = bad[1].baseFee - 1; // maxFee < baseFee
        bad[2].maxMultiplierWad = 0.9e18; // k < 1x
        bad[3].maxMultiplierWad = 2e18 + 1; // k > 2x
        bad[4].oracleAlertAge = bad[4].maxOracleAge; // alert age must be < hard max
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
            curatedHook.setConfig(bad[i]);
        }
    }

    /// @notice setConfig enforces oracleAlertAge < maxOracleAge for any pair (ARCHITECTURE §12 invariant).
    ///         D5: and maxOracleAge ≤ 900 s (owner).
    function testFuzz_setConfig_oracleAges(uint256 alertAge, uint256 maxAge) public {
        alertAge = bound(alertAge, 0, 1 days);
        maxAge = bound(maxAge, 0, 1 days);
        HookConfig memory c = defaultHookConfig();
        c.oracleAlertAge = alertAge;
        c.maxOracleAge = maxAge;
        bool bad = alertAge >= maxAge || maxAge > 900;
        if (bad) vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setConfig(c);
        if (!bad) assertEq(abi.encode(curatedHook.config()), abi.encode(c));
    }

    /// @notice Each D5 bound at its edge: the edge value is accepted, one beyond is rejected.
    function test_setConfig_boundEdges() public {
        HookConfig memory c;
        // maxOracleAge ≤ 900
        c = defaultHookConfig();
        c.maxOracleAge = 900;
        curatedHook.setConfig(c);
        c.maxOracleAge = 901;
        _expectBounds(c);
        // oracleAlertAge = maxOracleAge − 1 is the largest alert age
        c = defaultHookConfig();
        c.oracleAlertAge = c.maxOracleAge - 1;
        curatedHook.setConfig(c);
        // maxPoolOracleDeviationBps ≤ 10,000
        c = defaultHookConfig();
        c.maxPoolOracleDeviationBps = 10_000;
        curatedHook.setConfig(c);
        c.maxPoolOracleDeviationBps = 10_001;
        _expectBounds(c);
        // caps > 0
        c = defaultHookConfig();
        c.oracleGas = 1;
        curatedHook.setConfig(c);
        c.oracleGas = 0;
        _expectBounds(c);
        c = defaultHookConfig();
        c.triggerGas = 0;
        _expectBounds(c);
        c = defaultHookConfig();
        c.riskGas = 0;
        _expectBounds(c);
        // caps < 2^24 (also far over the margin)
        c = defaultHookConfig();
        c.riskGas = 1 << 24;
        _expectBounds(c);
        // baseFee is fixed at deployment
        c = defaultHookConfig();
        c.baseFee = 3001;
        c.maxFee = 6000;
        _expectBounds(c);
        c.baseFee = 2999;
        _expectBounds(c);
        // maxFee ≤ MAX_LP_FEE
        c = defaultHookConfig();
        c.maxFee = 1_000_000;
        curatedHook.setConfig(c);
        c.maxFee = 1_000_001;
        _expectBounds(c);
    }

    /// @notice The integrator margin bound is exact: with the oracle and trigger caps fixed, the largest riskGas whose
    ///         margin is ≤ 120,000 is accepted and the next one is rejected. The final default caps pass (≈ 99.4k).
    function test_setConfig_integratorMarginEdge() public {
        HookConfig memory c = budgetHookConfig();
        curatedHook.setConfig(c);
        assertEq(curatedHook.integratorMargin(c.oracleGas, c.triggerGas, c.riskGas), _gasBudgetMargin(c));
        assertLe(_gasBudgetMargin(c), 120_000);

        uint256 lo = c.riskGas;
        uint256 hi = 200_000;
        while (hi - lo > 1) {
            uint256 mid = (lo + hi) / 2;
            if (curatedHook.integratorMargin(c.oracleGas, c.triggerGas, mid) <= 120_000) lo = mid;
            else hi = mid;
        }
        c.riskGas = lo;
        curatedHook.setConfig(c);
        assertEq(curatedHook.config().riskGas, lo);
        c.riskGas = lo + 1;
        assertGt(curatedHook.integratorMargin(c.oracleGas, c.triggerGas, c.riskGas), 120_000);
        _expectBounds(c);
        assertEq(curatedHook.config().riskGas, lo, "rejected config not applied");
    }

    /// @notice The hook's on-chain margin equals the test budget's formula for any caps.
    function testFuzz_integratorMargin_matchesGasBudget(uint24 o, uint24 t, uint24 k) public view {
        HookConfig memory c;
        (c.oracleGas, c.triggerGas, c.riskGas) = (o, t, k);
        assertEq(curatedHook.integratorMargin(o, t, k), _gasBudgetMargin(c));
    }

    /// @notice Packed storage round trip: any in-bounds config reads back exactly through config(); the targets and
    ///         the pause flag sharing its slots are untouched.
    function testFuzz_setConfig_packedRoundTrip(
        uint24 minFee,
        uint24 maxFee,
        uint256 k,
        uint256 alertAge,
        uint256 maxAge,
        uint256 og,
        uint256 tg,
        uint256 rg,
        uint256 dev,
        bool paused
    ) public {
        curatedHook.setSurchargePaused(paused);
        HookConfig memory c = defaultHookConfig();
        c.minFee = uint24(bound(minFee, 0, 3000));
        c.maxFee = uint24(bound(maxFee, 3000, 1_000_000));
        c.maxMultiplierWad = bound(k, 1e18, 2e18);
        c.maxOracleAge = bound(maxAge, 1, 900);
        c.oracleAlertAge = bound(alertAge, 0, c.maxOracleAge - 1);
        c.oracleGas = bound(og, 1, 30_000);
        c.triggerGas = bound(tg, 1, 30_000);
        c.riskGas = bound(rg, 1, 30_000);
        c.maxPoolOracleDeviationBps = bound(dev, 0, 10_000);
        curatedHook.setConfig(c);
        assertEq(abi.encode(curatedHook.config()), abi.encode(c));
        assertEq(curatedHook.surchargePaused(), paused);
        assertEq(address(curatedHook.oracle()), address(oracle));
        assertEq(address(curatedHook.trigger()), address(mockTrigger));
        assertEq(address(curatedHook.riskEngine()), address(mockRisk));
    }

    /// @notice The final defaults meet ARCHITECTURE §12: heartbeat (300 s) < oracleAlertAge < maxOracleAge ≤ 900 s,
    ///         caps = GasBudget's final caps, margin ≤ 120k.
    function test_defaults_meetParameterRules() public view {
        HookConfig memory c = budgetHookConfig();
        assertLt(HEARTBEAT, c.oracleAlertAge, "heartbeat < oracleAlertAge");
        assertLt(c.oracleAlertAge, c.maxOracleAge);
        assertLe(c.maxOracleAge, curatedHook.MAX_MAX_ORACLE_AGE());
        assertEq(c.oracleGas, 10_800);
        assertEq(c.triggerGas, 10_200);
        assertEq(c.riskGas, 56_100);
        assertLe(curatedHook.integratorMargin(c.oracleGas, c.triggerGas, c.riskGas), 120_000);
        assertLt(HEARTBEAT, curatedHook.config().oracleAlertAge, "deployed config too");
    }

    /// @notice W/k cross-check (D5 answer 3): W stays in B1, k ≤ 2e18 is enforced by the hook. B1's k ceiling equals
    ///         the hook's, B1's default (W, k) is valid there, and the hook accepts exactly B1's k range.
    function test_crossCheck_triggerWindowAndK() public {
        TimeWindowTrigger b1 = new TimeWindowTrigger(address(this), 12, 5, 2e18);
        assertEq(b1.MAX_K_WAD(), FeeClamp.MAX_MULTIPLIER_WAD, "B1 k ceiling = hook k ceiling");
        assertEq(b1.MIN_K_WAD(), 1e18);
        assertTrue(b1.isAllowedWindow(b1.DEFAULT_WINDOW()));
        assertLe(b1.DEFAULT_K_WAD(), budgetHookConfig().maxMultiplierWad);
        curatedHook.setMaxMultiplier(b1.MAX_K_WAD());
        curatedHook.setMaxMultiplier(b1.MIN_K_WAD());
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setMaxMultiplier(b1.MAX_K_WAD() + 1);
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setMaxMultiplier(b1.MIN_K_WAD() - 1);
    }

    uint256 internal constant HEARTBEAT = 300; // ARCHITECTURE §12 oracle push rule (G1 heartbeat)

    function _expectBounds(HookConfig memory c) internal {
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setConfig(c);
    }

    function _gasBudgetMargin(HookConfig memory c) internal pure returns (uint256) {
        return GasBudget.integratorMargin(c.oracleGas, c.triggerGas, c.riskGas);
    }

    // ================================================================== setMaxMultiplier

    function test_setMaxMultiplier_admin_anyValueInBounds() public {
        curatedHook.setMaxMultiplier(1.5e18);
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.MaxMultiplierSet(2e18);
        curatedHook.setMaxMultiplier(2e18); // raising is the timelock's right
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
    }

    function test_setMaxMultiplier_outOfBounds_reverts() public {
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setMaxMultiplier(1e18 - 1);
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setMaxMultiplier(2e18 + 1);
        vm.prank(guardian);
        vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setMaxMultiplier(0.5e18);
    }

    /// @notice F1 H-a (owner, D5): the Guardian (GUARDIAN_ROLE) lowers k and may also raise it back within bounds;
    ///         the Guardian contract enforces who may relax, the hook trusts it. Events as for the timelock.
    function test_setMaxMultiplier_guardian_lowersAndRelaxes() public {
        vm.prank(guardian);
        curatedHook.setMaxMultiplier(1.5e18); // REDUCED mode
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);

        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.MaxMultiplierSet(2e18);
        vm.prank(guardian);
        curatedHook.setMaxMultiplier(2e18); // relax, allowed since D5 (H-a)
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
    }

    /// @notice Guardian: any value in [1e18, 2e18] whatever the current cap; outside → ParameterOutOfBounds.
    function testFuzz_setMaxMultiplier_guardian(uint256 current, uint256 m) public {
        current = bound(current, 1e18, 2e18);
        curatedHook.setMaxMultiplier(current);
        bool inBounds = m >= 1e18 && m <= 2e18;
        if (!inBounds) vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        vm.prank(guardian);
        curatedHook.setMaxMultiplier(m);
        assertEq(curatedHook.config().maxMultiplierWad, inBounds ? m : current);
    }

    function test_setMaxMultiplier_stranger_reverts() public {
        _expectUnauthorized(alice, Roles.GUARDIAN_ROLE);
        vm.prank(alice);
        curatedHook.setMaxMultiplier(1.5e18);
    }

    // ================================================================== setSurchargePaused

    /// @notice F1 H-a (owner, D5): the Guardian pauses and may also unpause; the timelock may do both.
    function test_setSurchargePaused_guardianPausesAndUnpauses() public {
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.SurchargePausedSet(true);
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        assertTrue(curatedHook.surchargePaused());

        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.SurchargePausedSet(false);
        vm.prank(guardian);
        curatedHook.setSurchargePaused(false); // relax, allowed since D5 (H-a)
        assertFalse(curatedHook.surchargePaused());

        curatedHook.setSurchargePaused(true); // admin (timelock)
        curatedHook.setSurchargePaused(false); // admin (timelock)
        assertFalse(curatedHook.surchargePaused());
        curatedHook.setSurchargePaused(true); // admin may also pause
        assertTrue(curatedHook.surchargePaused());
    }

    function test_setSurchargePaused_stranger_reverts() public {
        _expectUnauthorized(alice, Roles.GUARDIAN_ROLE);
        vm.prank(alice);
        curatedHook.setSurchargePaused(true);
    }

    // ================================================================== helpers

    function startPrice() internal pure returns (uint160) {
        return 4_478_429_829_066_406_215_839_825; // any valid price; the init path is covered in the init tests
    }

    function _expectUnauthorized(address account, bytes32 role) internal {
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, account, role));
    }
}
