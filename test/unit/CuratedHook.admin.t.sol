// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";

/// @notice D1: strategy registration and the setters' access control, events and guardian rules (ICuratedHook).
///         D5 adds the parameter bounds (gas caps, integrator margin).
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
        address o = makeAddr("oracle2");
        address t = makeAddr("trigger2");
        address r = makeAddr("risk2");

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
    function testFuzz_setConfig_oracleAges(uint256 alertAge, uint256 maxAge) public {
        alertAge = bound(alertAge, 0, 1 days);
        maxAge = bound(maxAge, 0, 1 days);
        HookConfig memory c = defaultHookConfig();
        c.oracleAlertAge = alertAge;
        c.maxOracleAge = maxAge;
        if (alertAge >= maxAge) vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        curatedHook.setConfig(c);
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

    function test_setMaxMultiplier_guardian_onlyLower() public {
        vm.prank(guardian);
        curatedHook.setMaxMultiplier(1.5e18); // REDUCED mode
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);

        vm.prank(guardian);
        curatedHook.setMaxMultiplier(1.5e18); // equal: allowed (not an increase)

        vm.prank(guardian);
        vm.expectRevert(ICuratedHook.CuratedHook__NotRiskReducing.selector);
        curatedHook.setMaxMultiplier(1.6e18);
    }

    function testFuzz_setMaxMultiplier_guardian(uint256 m) public {
        m = bound(m, 1e18, 2e18);
        curatedHook.setMaxMultiplier(1.7e18);
        vm.prank(guardian);
        if (m > 1.7e18) vm.expectRevert(ICuratedHook.CuratedHook__NotRiskReducing.selector);
        curatedHook.setMaxMultiplier(m);
        assertEq(curatedHook.config().maxMultiplierWad, m > 1.7e18 ? 1.7e18 : m);
    }

    function test_setMaxMultiplier_stranger_reverts() public {
        _expectUnauthorized(alice, Roles.GUARDIAN_ROLE);
        vm.prank(alice);
        curatedHook.setMaxMultiplier(1.5e18);
    }

    // ================================================================== setSurchargePaused

    function test_setSurchargePaused_guardianPauses_onlyAdminUnpauses() public {
        vm.expectEmit(address(curatedHook));
        emit ICuratedHook.SurchargePausedSet(true);
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        assertTrue(curatedHook.surchargePaused());

        vm.prank(guardian);
        vm.expectRevert(ICuratedHook.CuratedHook__NotRiskReducing.selector);
        curatedHook.setSurchargePaused(false);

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
