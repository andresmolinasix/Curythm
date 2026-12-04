// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {Guardian} from "../../src/Guardian.sol";
import {
    GUARDIAN_FLAG_DEPOSITS,
    GUARDIAN_FLAG_EXIT,
    GUARDIAN_FLAG_FALLBACK,
    GUARDIAN_FLAG_SURCHARGE_OFF,
    GUARDIAN_FLAG_SURCHARGE_REDUCED,
    GuardianState,
    SET_BY_MONITOR,
    SET_BY_MULTISIG,
    SET_BY_NONE,
    SURCHARGE_MODE_NORMAL,
    SURCHARGE_MODE_OFF,
    SURCHARGE_MODE_REDUCED
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {ICuratedVault} from "../../src/interfaces/ICuratedVault.sol";
import {IGuardian} from "../../src/interfaces/IGuardian.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {GuardianFixtures, RoleCheckingTarget} from "../utils/GuardianFixtures.sol";

/// @notice F3: the Guardian against the T0.2 mocks. Flag kinds used by the helpers:
///         0 = surcharge REDUCED step, 1 = surcharge OFF step (from REDUCED), 2 = fallback, 3 = deposits.
contract GuardianTest is GuardianFixtures {
    bytes32 internal constant R = "reason";
    bytes32 internal ADMIN;

    function setUp() public {
        deployGuardian();
        ADMIN = g.DEFAULT_ADMIN_ROLE();
    }

    // ================================================================== constructor

    function test_constructor_setsTargetsAndDefaults() public view {
        assertEq(address(g.hook()), address(mHook));
        assertEq(address(g.strategy()), address(mStrategy));
        assertEq(address(g.vault()), address(mVault));
        assertEq(g.reducedMultiplierWad(), 1.5e18);
        assertTrue(g.hasRole(ADMIN, timelock));
        assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
        for (uint8 f = 1; f <= 5; ++f) {
            assertEq(g.setBy(f), SET_BY_NONE);
        }
    }

    function test_constructor_zeroAddresses_revert() public {
        ICuratedHook h = ICuratedHook(address(mHook));
        IStrategyManager s = IStrategyManager(address(mStrategy));
        ICuratedVault v = ICuratedVault(address(mVault));
        vm.expectRevert(Guardian.Guardian__ZeroAddress.selector);
        new Guardian(address(0), h, s, v, 1.5e18);
        vm.expectRevert(Guardian.Guardian__ZeroAddress.selector);
        new Guardian(timelock, ICuratedHook(address(0)), s, v, 1.5e18);
        vm.expectRevert(Guardian.Guardian__ZeroAddress.selector);
        new Guardian(timelock, h, IStrategyManager(address(0)), v, 1.5e18);
        vm.expectRevert(Guardian.Guardian__ZeroAddress.selector);
        new Guardian(timelock, h, s, ICuratedVault(address(0)), 1.5e18);
    }

    function test_constructor_reducedOutOfBounds_reverts() public {
        ICuratedHook h = ICuratedHook(address(mHook));
        IStrategyManager s = IStrategyManager(address(mStrategy));
        ICuratedVault v = ICuratedVault(address(mVault));
        vm.expectRevert(IGuardian.Guardian__ParameterOutOfBounds.selector);
        new Guardian(timelock, h, s, v, 1e18 - 1);
        vm.expectRevert(IGuardian.Guardian__ParameterOutOfBounds.selector);
        new Guardian(timelock, h, s, v, 2e18);
    }

    // ================================================================== each flag applies its action (T21)

    function test_eachFlag_appliesOnlyItsAction() public {
        vm.expectCall(address(mHook), abi.encodeCall(ICuratedHook.setMaxMultiplier, (1.5e18)));
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        assertEq(hookCap(), 1.5e18);
        _assertOthers(false, false, false, false);

        vm.expectCall(address(mHook), abi.encodeCall(ICuratedHook.setSurchargePaused, (true)));
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        _assertOthers(true, false, false, false);

        vm.expectCall(address(mStrategy), abi.encodeCall(IStrategyManager.setFallbackActive, (true)));
        vm.prank(monitor);
        g.activateFallback(R);
        _assertOthers(true, true, false, false);

        vm.expectCall(address(mVault), abi.encodeCall(ICuratedVault.setDepositsPaused, (true)));
        vm.prank(monitor);
        g.pauseDeposits(R);
        _assertOthers(true, true, true, false);

        vm.expectCall(address(mStrategy), abi.encodeCall(IStrategyManager.setExitMode, (true)));
        vm.prank(multisig);
        g.enterExit(R);
        _assertOthers(true, true, true, true);
    }

    /// @notice Each flag set and cleared alone leaves the other three (and their targets) untouched.
    function test_flagsIndependent() public {
        for (uint256 k; k < 3; ++k) {
            uint256 kind = k == 0 ? 0 : k + 1; // REDUCED, fallback, deposits
            _tighten(kind, monitor);
            _assertOnly(kind);
            _relax(kind, multisig);
            _assertOthers(false, false, false, false);
            assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
        }
    }

    function test_tightenSurcharge_normalToOff_appliesBothSteps() public {
        vm.expectCall(address(mHook), abi.encodeCall(ICuratedHook.setMaxMultiplier, (1.5e18)));
        vm.expectCall(address(mHook), abi.encodeCall(ICuratedHook.setSurchargePaused, (true)));
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_REDUCED), SET_BY_MONITOR);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF), SET_BY_MONITOR);
        assertTrue(mHook.surchargePaused());
        assertEq(hookCap(), 1.5e18);
    }

    function test_tightenSurcharge_emitsEvent() public {
        vm.expectEmit(address(g));
        emit IGuardian.SurchargeModeSet(SURCHARGE_MODE_NORMAL, SURCHARGE_MODE_REDUCED, R);
        vm.prank(multisig);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
    }

    function test_tightenSurcharge_invalidMode_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(IGuardian.Guardian__InvalidSurchargeMode.selector, 3));
        vm.prank(multisig);
        g.tightenSurcharge(3, R);
    }

    /// @notice If the hook's cap is already below the reduced value, the REDUCED step keeps it (never raises k).
    function test_reduced_appliesMinOfReducedAndCap() public {
        _setHookCap(1.2e18);
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        assertEq(hookCap(), 1.2e18);
        (uint256 saved, uint256 applied) = g.savedCaps();
        assertEq(saved, 1.2e18);
        assertEq(applied, 1.2e18);
    }

    // ================================================================== provenance (owner, F1)

    function test_monitorSetFlag_multisigClears() public {
        for (uint256 kind; kind < 4; ++kind) {
            if (kind == 1) _tighten(0, monitor); // OFF step needs REDUCED first
            _tighten(kind, monitor);
            _relax(kind, multisig);
            if (kind == 1) _relax(0, multisig);
            _assertOthers(false, false, false, false);
            assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
            assertEq(hookCap(), HOOK_CAP);
        }
    }

    function test_multisigSetFlag_multisigCannotClear() public {
        for (uint256 kind; kind < 4; ++kind) {
            if (kind == 1) _tighten(0, multisig);
            _tighten(kind, multisig);
            expectUnauthorized(multisig, ADMIN);
            _relax(kind, multisig);
            _relax(kind, timelock);
            if (kind == 1) _relax(0, timelock);
            _assertOthers(false, false, false, false);
        }
    }

    function test_monitorCannotRelax() public {
        vm.startPrank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        g.activateFallback(R);
        g.pauseDeposits(R);
        vm.stopPrank();
        expectUnauthorized(monitor, ADMIN);
        vm.prank(monitor);
        g.relaxSurcharge(SURCHARGE_MODE_REDUCED, R);
        expectUnauthorized(monitor, ADMIN);
        vm.prank(monitor);
        g.deactivateFallback(R);
        expectUnauthorized(monitor, ADMIN);
        vm.prank(monitor);
        g.unpauseDeposits(R);
        expectUnauthorized(monitor, ADMIN);
        vm.prank(monitor);
        g.leaveExit(R);
        expectUnauthorized(monitor, ADMIN);
        vm.prank(monitor);
        g.setReducedMultiplier(1.2e18);
    }

    function test_monitorCannotEnterExit() public {
        expectUnauthorized(monitor, Roles.GUARDIAN_ROLE);
        vm.prank(monitor);
        g.enterExit(R);
        assertFalse(g.exitMode());
        assertFalse(mStrategy.exitMode());
        assertFalse(g.depositsPaused());
        assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_NONE);
    }

    function test_surchargeSteps_provenancePerStep() public {
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        vm.prank(multisig);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_REDUCED), SET_BY_MONITOR);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF), SET_BY_MULTISIG);

        // OFF → REDUCED clears the multisig-set step: timelock only. OFF → NORMAL too.
        expectUnauthorized(multisig, ADMIN);
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_REDUCED, R);
        expectUnauthorized(multisig, ADMIN);
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);

        vm.prank(timelock);
        g.relaxSurcharge(SURCHARGE_MODE_REDUCED, R);
        assertFalse(mHook.surchargePaused());
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF), SET_BY_NONE);

        // The remaining REDUCED step was monitor-set: the multisig may clear it.
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
        assertEq(hookCap(), HOOK_CAP);
    }

    /// @notice OFF (monitor) over REDUCED (multisig): the multisig may clear OFF but not REDUCED.
    function test_surchargeSteps_multisigClearsMonitorOffOnly() public {
        vm.prank(multisig);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_REDUCED, R);
        expectUnauthorized(multisig, ADMIN);
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
    }

    function test_reassertSetFlag_revertsAlreadySet_forEveryone() public {
        vm.startPrank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        g.activateFallback(R);
        g.pauseDeposits(R);
        vm.stopPrank();
        vm.prank(multisig);
        g.enterExit(R);

        address[3] memory callers = [monitor, multisig, both];
        for (uint256 i; i < callers.length; ++i) {
            vm.startPrank(callers[i]);
            vm.expectRevert(
                abi.encodeWithSelector(
                    IGuardian.Guardian__NotTightening.selector, SURCHARGE_MODE_OFF, SURCHARGE_MODE_OFF
                )
            );
            g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
            vm.expectRevert(IGuardian.Guardian__AlreadySet.selector);
            g.activateFallback(R);
            vm.expectRevert(IGuardian.Guardian__AlreadySet.selector);
            g.pauseDeposits(R);
            vm.stopPrank();
        }
        vm.prank(multisig);
        vm.expectRevert(IGuardian.Guardian__AlreadySet.selector);
        g.enterExit(R);
        // provenance unchanged by the re-assertions
        assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK), SET_BY_MONITOR);
        assertEq(g.setBy(GUARDIAN_FLAG_DEPOSITS), SET_BY_MONITOR);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF), SET_BY_MONITOR);
    }

    function test_setBy_tracksProvenance() public {
        vm.prank(monitor);
        g.activateFallback(R);
        vm.prank(multisig);
        g.pauseDeposits(R);
        vm.prank(both);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK), SET_BY_MONITOR);
        assertEq(g.setBy(GUARDIAN_FLAG_DEPOSITS), SET_BY_MULTISIG);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_REDUCED), SET_BY_MULTISIG, "both roles = multisig");
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF), SET_BY_NONE);
        assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_NONE);
        vm.prank(multisig);
        g.enterExit(R);
        assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_MULTISIG);
    }

    function test_state_matchesIndividualViews() public {
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        vm.prank(multisig);
        g.enterExit(R);
        GuardianState memory s = g.state();
        assertEq(s.surchargeMode, SURCHARGE_MODE_REDUCED);
        assertFalse(s.fallbackActive);
        assertTrue(s.depositsPaused);
        assertTrue(s.exitMode);
    }

    function test_setBy_invalidFlag_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(IGuardian.Guardian__InvalidFlag.selector, 0));
        g.setBy(0);
        vm.expectRevert(abi.encodeWithSelector(IGuardian.Guardian__InvalidFlag.selector, 6));
        g.setBy(6);
    }

    /// @notice Ids 1–5 are valid; 0 and 6..255 revert.
    function testFuzz_setBy_invalidFlag_reverts(uint8 flag) public {
        if (flag >= 1 && flag <= 5) {
            assertEq(g.setBy(flag), SET_BY_NONE);
        } else {
            vm.expectRevert(abi.encodeWithSelector(IGuardian.Guardian__InvalidFlag.selector, flag));
            g.setBy(flag);
        }
    }

    function test_bothRoles_countsAsMultisig_andMayRelaxMonitorSet() public {
        vm.prank(monitor);
        g.activateFallback(R);
        vm.prank(both);
        g.deactivateFallback(R);
        assertFalse(mStrategy.fallbackActive());
    }

    // ================================================================== tighten / relax access

    function testFuzz_tighten_stranger_reverts(address caller) public {
        vm.assume(!g.hasRole(Roles.GUARDIAN_ROLE, caller) && !g.hasRole(Roles.MONITOR_ROLE, caller));
        vm.startPrank(caller);
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        g.activateFallback(R);
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        g.pauseDeposits(R);
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        g.enterExit(R);
        vm.stopPrank();
    }

    function testFuzz_relax_stranger_reverts(address caller) public {
        vm.assume(!g.hasRole(Roles.GUARDIAN_ROLE, caller) && caller != timelock);
        vm.startPrank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        g.activateFallback(R);
        g.pauseDeposits(R);
        vm.stopPrank();
        vm.startPrank(caller);
        expectUnauthorized(caller, ADMIN);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        expectUnauthorized(caller, ADMIN);
        g.deactivateFallback(R);
        expectUnauthorized(caller, ADMIN);
        g.unpauseDeposits(R);
        vm.stopPrank();
    }

    function test_relax_direction_reverts() public {
        vm.startPrank(timelock);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGuardian.Guardian__NotRelaxing.selector, SURCHARGE_MODE_NORMAL, SURCHARGE_MODE_NORMAL
            )
        );
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        vm.expectRevert(abi.encodeWithSelector(IGuardian.Guardian__InvalidSurchargeMode.selector, 7));
        g.relaxSurcharge(7, R);
        vm.expectRevert(IGuardian.Guardian__AlreadySet.selector);
        g.deactivateFallback(R);
        vm.expectRevert(IGuardian.Guardian__AlreadySet.selector);
        g.unpauseDeposits(R);
        vm.expectRevert(IGuardian.Guardian__AlreadySet.selector);
        g.leaveExit(R);
        vm.stopPrank();
    }

    function test_timelockCanRelaxEverything() public {
        vm.startPrank(multisig);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        g.activateFallback(R);
        g.enterExit(R);
        vm.stopPrank();
        vm.startPrank(timelock);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        g.deactivateFallback(R);
        g.leaveExit(R);
        g.unpauseDeposits(R);
        vm.stopPrank();
        _assertOthers(false, false, false, false);
        assertEq(hookCap(), HOOK_CAP);
        for (uint8 f = 1; f <= 5; ++f) {
            assertEq(g.setBy(f), SET_BY_NONE);
        }
    }

    // ================================================================== saved cap (owner, F3 Q1)

    function test_relax_restoresSavedCap() public {
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        vm.expectEmit(address(g));
        emit Guardian.MaxMultiplierRestored(HOOK_CAP);
        vm.expectCall(address(mHook), abi.encodeCall(ICuratedHook.setMaxMultiplier, (HOOK_CAP)));
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        assertEq(hookCap(), HOOK_CAP);
        (uint256 saved, uint256 applied) = g.savedCaps();
        assertEq(saved + applied, 0);
    }

    /// @notice The timelock changed the hook cap after the REDUCED step: the relax keeps the timelock's value.
    function test_relax_skipsRestoreWhenTimelockChangedCap() public {
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        _setHookCap(1.3e18); // the timelock, directly on the hook
        vm.expectEmit(address(g));
        emit Guardian.MaxMultiplierRestoreSkipped(1.3e18, 1.5e18);
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        assertEq(hookCap(), 1.3e18);
        assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
    }

    // ================================================================== reduced multiplier (owner, F3 Q2)

    function test_setReducedMultiplier_timelockOnly_bounds() public {
        expectUnauthorized(multisig, ADMIN);
        vm.prank(multisig);
        g.setReducedMultiplier(1.2e18);
        vm.startPrank(timelock);
        vm.expectRevert(IGuardian.Guardian__ParameterOutOfBounds.selector);
        g.setReducedMultiplier(1e18 - 1);
        vm.expectRevert(IGuardian.Guardian__ParameterOutOfBounds.selector);
        g.setReducedMultiplier(2e18);
        vm.expectEmit(address(g));
        emit IGuardian.ReducedMultiplierSet(1e18);
        g.setReducedMultiplier(1e18);
        g.setReducedMultiplier(2e18 - 1);
        vm.stopPrank();
        assertEq(g.reducedMultiplierWad(), 2e18 - 1);
    }

    function test_setReducedMultiplier_appliesAtNextTightenOnly() public {
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        vm.prank(timelock);
        g.setReducedMultiplier(1.2e18);
        assertEq(hookCap(), 1.5e18, "not re-applied while REDUCED");
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        vm.prank(monitor);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        assertEq(hookCap(), 1.2e18);
    }

    // ================================================================== exit mode

    function test_enterExit_pausesDeposits_multisigProvenance() public {
        vm.expectCall(address(mStrategy), abi.encodeCall(IStrategyManager.setExitMode, (true)));
        vm.expectCall(address(mVault), abi.encodeCall(ICuratedVault.setDepositsPaused, (true)));
        vm.prank(multisig);
        g.enterExit(R);
        assertTrue(g.exitMode() && g.depositsPaused());
        assertTrue(mStrategy.exitMode() && mStrategy.isPulled());
        assertTrue(mVault.depositsPaused());
        assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_MULTISIG);
        assertEq(g.setBy(GUARDIAN_FLAG_DEPOSITS), SET_BY_MULTISIG);
    }

    /// @notice Deposits already paused by the monitor: exit keeps their provenance and doesn't call the vault again.
    function test_enterExit_depositsAlreadyPaused_provenanceUnchanged() public {
        vm.prank(monitor);
        g.pauseDeposits(R);
        vm.expectCall(address(mVault), abi.encodeCall(ICuratedVault.setDepositsPaused, (true)), 0);
        vm.prank(multisig);
        g.enterExit(R);
        assertEq(g.setBy(GUARDIAN_FLAG_DEPOSITS), SET_BY_MONITOR);
    }

    /// @notice Owner F3 Q3: unpausing deposits during exit reverts Guardian__ExitModeActive, whoever calls.
    function test_unpauseDeposits_duringExit_reverts() public {
        vm.prank(monitor);
        g.pauseDeposits(R);
        vm.prank(multisig);
        g.enterExit(R);
        vm.prank(multisig);
        vm.expectRevert(Guardian.Guardian__ExitModeActive.selector);
        g.unpauseDeposits(R);
        vm.prank(timelock);
        vm.expectRevert(Guardian.Guardian__ExitModeActive.selector);
        g.unpauseDeposits(R);
    }

    function test_leaveExit_timelockOnly_depositsStayPaused() public {
        vm.prank(multisig);
        g.enterExit(R);
        expectUnauthorized(multisig, ADMIN);
        vm.prank(multisig);
        g.leaveExit(R);
        vm.expectCall(address(mStrategy), abi.encodeCall(IStrategyManager.setExitMode, (false)));
        vm.prank(timelock);
        g.leaveExit(R);
        assertFalse(g.exitMode());
        assertTrue(g.depositsPaused(), "deposits stay paused");
        assertTrue(mVault.depositsPaused());
        assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_NONE);
        // Deposits were multisig-set by exit: still timelock-only.
        expectUnauthorized(multisig, ADMIN);
        vm.prank(multisig);
        g.unpauseDeposits(R);
    }

    // ================================================================== target reverts: all or nothing (T21)

    function test_targetReverts_flagUnchanged() public {
        vm.mockCallRevert(address(mStrategy), abi.encodeCall(IStrategyManager.setFallbackActive, (true)), "boom");
        vm.prank(monitor);
        vm.expectRevert(bytes("boom"));
        g.activateFallback(R);
        assertFalse(g.fallbackActive());
        assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK), SET_BY_NONE);

        vm.mockCallRevert(address(mVault), abi.encodeCall(ICuratedVault.setDepositsPaused, (true)), "boom");
        vm.prank(monitor);
        vm.expectRevert(bytes("boom"));
        g.pauseDeposits(R);
        assertFalse(g.depositsPaused());

        vm.mockCallRevert(address(mHook), abi.encodeCall(ICuratedHook.setSurchargePaused, (true)), "boom");
        vm.prank(monitor);
        vm.expectRevert(bytes("boom"));
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_REDUCED), SET_BY_NONE);
        assertEq(hookCap(), HOOK_CAP, "REDUCED step rolled back too");

        vm.mockCallRevert(address(mStrategy), abi.encodeCall(IStrategyManager.setExitMode, (true)), "boom");
        vm.prank(multisig);
        vm.expectRevert(bytes("boom"));
        g.enterExit(R);
        assertFalse(g.exitMode());
        assertFalse(g.depositsPaused());
    }

    function test_targetReverts_onRelax_flagStaysSet() public {
        vm.prank(monitor);
        g.activateFallback(R);
        vm.mockCallRevert(address(mStrategy), abi.encodeCall(IStrategyManager.setFallbackActive, (false)), "boom");
        vm.prank(multisig);
        vm.expectRevert(bytes("boom"));
        g.deactivateFallback(R);
        assertTrue(g.fallbackActive());
        assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK), SET_BY_MONITOR);
    }

    // ================================================================== keepers (owner, F1)

    function test_revokeKeeper_multisig_revokesOnStrategyAndVault() public {
        address k = makeAddr("keeper");
        vm.expectEmit(address(g));
        emit IGuardian.KeeperRevoked(k, multisig, R);
        vm.expectCall(address(mStrategy), abi.encodeCall(IStrategyManager.revokeKeeper, (k)));
        vm.expectCall(address(mVault), abi.encodeCall(ICuratedVault.revokeKeeper, (k)));
        vm.prank(multisig);
        g.revokeKeeper(k, R);
        assertEq(mStrategy.lastRevokedKeeper(), k);
        assertEq(mVault.lastRevokedKeeper(), k);
    }

    function test_revokeKeeper_monitor_reverts() public {
        expectUnauthorized(monitor, Roles.GUARDIAN_ROLE);
        vm.prank(monitor);
        g.revokeKeeper(makeAddr("keeper"), R);
    }

    function testFuzz_revokeKeeper_stranger_reverts(address caller) public {
        vm.assume(!g.hasRole(Roles.GUARDIAN_ROLE, caller));
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        vm.prank(caller);
        g.revokeKeeper(makeAddr("keeper"), R);
    }

    function test_revokeKeeper_zero_reverts() public {
        vm.prank(multisig);
        vm.expectRevert(IGuardian.Guardian__ParameterOutOfBounds.selector);
        g.revokeKeeper(address(0), R);
    }

    /// @notice With role-checking targets (the approved E rules): revokeKeeper removes KEEPER_ROLE on both and
    ///         leaves the key's other roles; the Guardian cannot grant KEEPER_ROLE.
    function test_revokeKeeper_onlyKeeperRole_andGuardianCannotGrant() public {
        (Guardian rg, RoleCheckingTarget s, RoleCheckingTarget v) = _roleCheckedGuardian();
        address k = makeAddr("keeper");
        vm.startPrank(timelock);
        s.grantRole(Roles.KEEPER_ROLE, k);
        v.grantRole(Roles.KEEPER_ROLE, k);
        s.grantRole(Roles.MONITOR_ROLE, k);
        vm.stopPrank();
        vm.prank(multisig);
        rg.revokeKeeper(k, R);
        assertFalse(s.hasRole(Roles.KEEPER_ROLE, k));
        assertFalse(v.hasRole(Roles.KEEPER_ROLE, k));
        assertTrue(s.hasRole(Roles.MONITOR_ROLE, k), "other roles kept");
        assertEq(s.getRoleAdmin(Roles.KEEPER_ROLE), ADMIN_ROLE);

        expectUnauthorized(address(rg), ADMIN_ROLE);
        vm.prank(address(rg));
        s.grantRole(Roles.KEEPER_ROLE, k);
    }

    /// @notice The multisig calls every Guardian function (fuzzed arguments) and grantRole on every target, directly:
    ///         no KEEPER_ROLE holder is ever added on the strategy or the vault (RoleMatrix replay).
    function testFuzz_multisigCannotGrantKeeper_anyRoute(uint256 seed, address account, bytes32 reason) public {
        vm.recordLogs();
        (Guardian rg, RoleCheckingTarget s, RoleCheckingTarget v) = _roleCheckedGuardian();
        recordRoleLogs();
        uint256 beforeS = holdersOf(address(s), Roles.KEEPER_ROLE).length;
        uint256 beforeV = holdersOf(address(v), Roles.KEEPER_ROLE).length;

        vm.startPrank(multisig);
        for (uint256 i; i < 12; ++i) {
            uint256 op = (seed >> (i * 4)) & 15;
            bytes memory data;
            if (op == 0) data = abi.encodeCall(IGuardian.tightenSurcharge, (uint8(seed >> 200) % 3, reason));
            else if (op == 1) data = abi.encodeCall(IGuardian.activateFallback, (reason));
            else if (op == 2) data = abi.encodeCall(IGuardian.pauseDeposits, (reason));
            else if (op == 3) data = abi.encodeCall(IGuardian.enterExit, (reason));
            else if (op == 4) data = abi.encodeCall(IGuardian.revokeKeeper, (account, reason));
            else if (op == 5) data = abi.encodeCall(IGuardian.relaxSurcharge, (uint8(seed >> 208) % 3, reason));
            else if (op == 6) data = abi.encodeCall(IGuardian.deactivateFallback, (reason));
            else if (op == 7) data = abi.encodeCall(IGuardian.unpauseDeposits, (reason));
            else if (op == 8) data = abi.encodeCall(IGuardian.leaveExit, (reason));
            else if (op == 9) data = abi.encodeCall(IGuardian.setReducedMultiplier, (seed % 3e18));
            else if (op == 10) data = abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, account));
            if (data.length != 0) {
                (bool ok,) = address(rg).call(data);
                ok;
            }
            (bool okS,) = address(s).call(abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, account)));
            (bool okV,) = address(v).call(abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, account)));
            assertFalse(okS || okV, "direct grant");
        }
        vm.stopPrank();
        recordRoleLogs();
        assertLe(holdersOf(address(s), Roles.KEEPER_ROLE).length, beforeS);
        assertLe(holdersOf(address(v), Roles.KEEPER_ROLE).length, beforeV);
    }

    // ================================================================== helpers

    /// @dev Tighten flag `kind` as `who` (0 REDUCED, 1 OFF, 2 fallback, 3 deposits).
    function _tighten(uint256 kind, address who) internal {
        vm.prank(who);
        if (kind == 0) g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        else if (kind == 1) g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        else if (kind == 2) g.activateFallback(R);
        else g.pauseDeposits(R);
    }

    /// @dev Relax flag `kind` as `who` (0 REDUCED → NORMAL, 1 OFF → REDUCED, 2 fallback, 3 deposits).
    function _relax(uint256 kind, address who) internal {
        vm.prank(who);
        if (kind == 0) g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        else if (kind == 1) g.relaxSurcharge(SURCHARGE_MODE_REDUCED, R);
        else if (kind == 2) g.deactivateFallback(R);
        else g.unpauseDeposits(R);
    }

    /// @dev Flags and their targets agree, with the expected values (surcharge OFF, fallback, deposits, exit).
    function _assertOthers(bool off, bool fb, bool dep, bool ex) internal view {
        assertEq(g.surchargeMode() == SURCHARGE_MODE_OFF, off);
        assertEq(mHook.surchargePaused(), off);
        assertEq(g.fallbackActive(), fb);
        assertEq(mStrategy.fallbackActive(), fb);
        assertEq(g.depositsPaused(), dep);
        assertEq(mVault.depositsPaused(), dep);
        assertEq(g.exitMode(), ex);
        assertEq(mStrategy.exitMode(), ex);
    }

    function _assertOnly(uint256 kind) internal view {
        assertEq(hookCap() < HOOK_CAP, kind == 0);
        _assertOthers(false, kind == 2, kind == 3, false);
    }

    function _setHookCap(uint256 cap) internal {
        mHook.setMaxMultiplier(cap);
    }

    function _roleCheckedGuardian() internal returns (Guardian rg, RoleCheckingTarget s, RoleCheckingTarget v) {
        s = new RoleCheckingTarget(timelock);
        v = new RoleCheckingTarget(timelock);
        rg = new Guardian(
            timelock, ICuratedHook(address(mHook)), IStrategyManager(address(s)), ICuratedVault(address(v)), 1.5e18
        );
        vm.startPrank(timelock);
        rg.grantRole(Roles.GUARDIAN_ROLE, multisig);
        rg.grantRole(Roles.MONITOR_ROLE, monitor);
        s.grantRole(Roles.GUARDIAN_ROLE, address(rg));
        v.grantRole(Roles.GUARDIAN_ROLE, address(rg));
        vm.stopPrank();
    }
}
