// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {Guardian} from "../../src/Guardian.sol";
import {
    GUARDIAN_FLAG_DEPOSITS,
    GUARDIAN_FLAG_EXIT,
    GUARDIAN_FLAG_FALLBACK,
    GUARDIAN_FLAG_SURCHARGE_OFF,
    GUARDIAN_FLAG_SURCHARGE_REDUCED,
    SET_BY_MONITOR,
    SET_BY_MULTISIG,
    SET_BY_NONE,
    SURCHARGE_MODE_NORMAL,
    SURCHARGE_MODE_OFF,
    SURCHARGE_MODE_REDUCED
} from "../../src/interfaces/CuratedTypes.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockCuratedHook} from "../mocks/MockCuratedHook.sol";
import {MockCuratedVault} from "../mocks/MockCuratedVault.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {GuardianFixtures} from "../utils/GuardianFixtures.sol";

/// @notice Drives the Guardian with five actors (multisig, monitor, both roles, timelock, stranger). Every call is a
///         try: reverts are expected. Ghosts count successes that the provenance rules forbid.
contract GuardianHandler is Test {
    Guardian internal g;
    MockCuratedHook internal h;
    address internal timelock;
    address[5] internal actors;

    uint256 public monitorRelaxes;
    uint256 public monitorEnteredExit;
    uint256 public nonTimelockExitLeaves;
    uint256 public multisigClearedMultisigSet;
    uint256 public calls;

    constructor(Guardian g_, MockCuratedHook h_, address[5] memory actors_, address timelock_) {
        (g, h, actors, timelock) = (g_, h_, actors_, timelock_);
    }

    function _actor(uint256 s) internal view returns (address) {
        return actors[s % 5];
    }

    function _isMonitorOnly(address a) internal view returns (bool) {
        return g.hasRole(Roles.MONITOR_ROLE, a) && !g.hasRole(Roles.GUARDIAN_ROLE, a);
    }

    function _isGuardianNotAdmin(address a) internal view returns (bool) {
        return g.hasRole(Roles.GUARDIAN_ROLE, a) && a != timelock;
    }

    function tightenSurcharge(uint256 s, uint8 mode) external {
        ++calls;
        vm.prank(_actor(s));
        try g.tightenSurcharge(mode % 4, "inv") {} catch {}
    }

    function activateFallback(uint256 s) external {
        ++calls;
        vm.prank(_actor(s));
        try g.activateFallback("inv") {} catch {}
    }

    function pauseDeposits(uint256 s) external {
        ++calls;
        vm.prank(_actor(s));
        try g.pauseDeposits("inv") {} catch {}
    }

    function enterExit(uint256 s) external {
        ++calls;
        address a = _actor(s);
        vm.prank(a);
        try g.enterExit("inv") {
            if (_isMonitorOnly(a)) ++monitorEnteredExit;
        } catch {}
    }

    function relaxSurcharge(uint256 s, uint8 mode) external {
        ++calls;
        address a = _actor(s);
        mode = mode % 4;
        uint8 from = g.surchargeMode();
        bool clearsMultisigOff = from == SURCHARGE_MODE_OFF && g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF) == SET_BY_MULTISIG;
        bool clearsMultisigReduced =
            mode == SURCHARGE_MODE_NORMAL && g.setBy(GUARDIAN_FLAG_SURCHARGE_REDUCED) == SET_BY_MULTISIG;
        vm.prank(a);
        try g.relaxSurcharge(mode, "inv") {
            if (_isMonitorOnly(a)) ++monitorRelaxes;
            if (_isGuardianNotAdmin(a) && (clearsMultisigOff || clearsMultisigReduced)) ++multisigClearedMultisigSet;
        } catch {}
    }

    function deactivateFallback(uint256 s) external {
        ++calls;
        address a = _actor(s);
        bool multisigSet = g.setBy(GUARDIAN_FLAG_FALLBACK) == SET_BY_MULTISIG;
        vm.prank(a);
        try g.deactivateFallback("inv") {
            if (_isMonitorOnly(a)) ++monitorRelaxes;
            if (_isGuardianNotAdmin(a) && multisigSet) ++multisigClearedMultisigSet;
        } catch {}
    }

    function unpauseDeposits(uint256 s) external {
        ++calls;
        address a = _actor(s);
        bool multisigSet = g.setBy(GUARDIAN_FLAG_DEPOSITS) == SET_BY_MULTISIG;
        vm.prank(a);
        try g.unpauseDeposits("inv") {
            if (_isMonitorOnly(a)) ++monitorRelaxes;
            if (_isGuardianNotAdmin(a) && multisigSet) ++multisigClearedMultisigSet;
        } catch {}
    }

    function leaveExit(uint256 s) external {
        ++calls;
        address a = _actor(s);
        vm.prank(a);
        try g.leaveExit("inv") {
            if (a != timelock) ++nonTimelockExitLeaves;
        } catch {}
    }

    function setReducedMultiplier(uint256 s, uint256 m) external {
        ++calls;
        vm.prank(_actor(s));
        try g.setReducedMultiplier(bound(m, 0.9e18, 2.1e18)) {} catch {}
    }

    /// @dev The timelock moves the hook cap directly (exercises the restore / skip branch).
    function timelockSetsHookCap(uint256 m) external {
        ++calls;
        h.setMaxMultiplier(bound(m, 1e18, 2e18));
    }
}

/// @notice F3 invariants: every flag equals its target's state (T21); setBy is NONE iff the step is clear; exit ⇒
///         deposits paused; exit is always multisig-set; the monitor never relaxes nor enters exit; only the timelock
///         leaves exit; the multisig never clears a multisig-set step.
contract GuardianInvariantTest is GuardianFixtures {
    GuardianHandler internal handler;

    function setUp() public {
        deployGuardian();
        handler = new GuardianHandler(g, mHook, [multisig, monitor, both, timelock, stranger], timelock);
        targetContract(address(handler));
    }

    function invariant_flagsMatchTargets() public view {
        assertEq(mHook.surchargePaused(), g.surchargeMode() == SURCHARGE_MODE_OFF);
        assertEq(mStrategy.fallbackActive(), g.fallbackActive());
        assertEq(mVault.depositsPaused(), g.depositsPaused());
        assertEq(mStrategy.exitMode(), g.exitMode());
        (uint256 saved, uint256 applied) = g.savedCaps();
        if (g.surchargeMode() == SURCHARGE_MODE_NORMAL) assertEq(saved + applied, 0);
        else assertLe(applied, saved);
    }

    function invariant_setByNoneIffClear() public view {
        uint8 mode = g.surchargeMode();
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_REDUCED) == SET_BY_NONE, mode == SURCHARGE_MODE_NORMAL);
        assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF) == SET_BY_NONE, mode != SURCHARGE_MODE_OFF);
        assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK) == SET_BY_NONE, !g.fallbackActive());
        assertEq(g.setBy(GUARDIAN_FLAG_DEPOSITS) == SET_BY_NONE, !g.depositsPaused());
        assertEq(g.setBy(GUARDIAN_FLAG_EXIT) == SET_BY_NONE, !g.exitMode());
        for (uint8 f = 1; f <= 5; ++f) {
            assertLe(g.setBy(f), SET_BY_MULTISIG);
        }
    }

    function invariant_exitImpliesDepositsPaused_andMultisigSet() public view {
        if (g.exitMode()) {
            assertTrue(g.depositsPaused());
            assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_MULTISIG);
        }
        assertTrue(g.surchargeMode() <= SURCHARGE_MODE_OFF);
        if (g.surchargeMode() == SURCHARGE_MODE_REDUCED) assertEq(g.setBy(GUARDIAN_FLAG_SURCHARGE_OFF), SET_BY_NONE);
        assertTrue(g.setBy(GUARDIAN_FLAG_EXIT) != SET_BY_MONITOR);
    }

    function invariant_provenanceRulesNeverBroken() public view {
        assertEq(handler.monitorRelaxes(), 0, "monitor relaxed");
        assertEq(handler.monitorEnteredExit(), 0, "monitor entered exit");
        assertEq(handler.nonTimelockExitLeaves(), 0, "non-timelock left exit");
        assertEq(handler.multisigClearedMultisigSet(), 0, "multisig cleared a multisig-set step");
    }

    function invariant_rolesUnchanged() public view {
        assertTrue(g.hasRole(ADMIN_ROLE, timelock));
        assertFalse(g.hasRole(ADMIN_ROLE, multisig) || g.hasRole(ADMIN_ROLE, monitor) || g.hasRole(ADMIN_ROLE, both));
        assertFalse(g.hasRole(Roles.GUARDIAN_ROLE, monitor));
        assertFalse(g.hasRole(Roles.KEEPER_ROLE, stranger));
    }
}
