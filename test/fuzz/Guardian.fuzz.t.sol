// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {SURCHARGE_MODE_NORMAL, SURCHARGE_MODE_OFF, SURCHARGE_MODE_REDUCED} from "../../src/interfaces/CuratedTypes.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {GuardianFixtures} from "../utils/GuardianFixtures.sol";

/// @notice F3: the provenance table, fuzzed. Any tightening caller × any flag × any relaxing caller:
///         - relaxer = timelock → allowed;
///         - relaxer holds GUARDIAN_ROLE (multisig, both) → allowed iff the flag was set by the monitor alone;
///         - anyone else (monitor, stranger) → AccessControlUnauthorizedAccount(relaxer, DEFAULT_ADMIN_ROLE).
contract GuardianFuzzTest is GuardianFixtures {
    bytes32 internal constant R = "fuzz";

    function setUp() public {
        deployGuardian();
    }

    function testFuzz_provenanceTable(uint8 kindSeed, uint8 setterSeed, uint8 relaxerSeed) public {
        address[3] memory setters = [multisig, monitor, both];
        address[5] memory relaxers = [multisig, monitor, both, timelock, stranger];
        uint256 kind = kindSeed % 4; // 0 REDUCED, 1 OFF, 2 fallback, 3 deposits
        address setter = setters[setterSeed % 3];
        address relaxer = relaxers[relaxerSeed % 5];

        // Tighten. For the OFF step, the REDUCED step is set by the same setter, and only OFF is relaxed.
        vm.startPrank(setter);
        if (kind == 0) g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        else if (kind == 1) g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        else if (kind == 2) g.activateFallback(R);
        else g.pauseDeposits(R);
        vm.stopPrank();

        bool relaxerIsGuardian = g.hasRole(Roles.GUARDIAN_ROLE, relaxer);
        bool allowed = relaxer == timelock || (relaxerIsGuardian && setter == monitor);
        if (!allowed) expectUnauthorized(relaxer, ADMIN_ROLE);
        vm.prank(relaxer);
        if (kind == 0) g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        else if (kind == 1) g.relaxSurcharge(SURCHARGE_MODE_REDUCED, R);
        else if (kind == 2) g.deactivateFallback(R);
        else g.unpauseDeposits(R);

        // Flag and target agree either way.
        if (kind == 0) {
            assertEq(g.surchargeMode(), allowed ? SURCHARGE_MODE_NORMAL : SURCHARGE_MODE_REDUCED);
            assertEq(hookCap(), allowed ? HOOK_CAP : 1.5e18);
        } else if (kind == 1) {
            assertEq(g.surchargeMode(), allowed ? SURCHARGE_MODE_REDUCED : SURCHARGE_MODE_OFF);
            assertEq(mHook.surchargePaused(), !allowed);
        } else if (kind == 2) {
            assertEq(g.fallbackActive(), !allowed);
            assertEq(mStrategy.fallbackActive(), !allowed);
        } else {
            assertEq(g.depositsPaused(), !allowed);
            assertEq(mVault.depositsPaused(), !allowed);
        }
    }

    /// @notice Tighten access: GUARDIAN_ROLE or MONITOR_ROLE for the three monitor-able flags; enterExit GUARDIAN only.
    function testFuzz_tightenAccess(address caller, uint8 which) public {
        bool isG = g.hasRole(Roles.GUARDIAN_ROLE, caller);
        bool isM = g.hasRole(Roles.MONITOR_ROLE, caller);
        which = which % 4;
        bool allowed = which == 3 ? isG : (isG || isM);
        if (!allowed) expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        vm.prank(caller);
        if (which == 0) g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        else if (which == 1) g.activateFallback(R);
        else if (which == 2) g.pauseDeposits(R);
        else g.enterExit(R);
    }
}
