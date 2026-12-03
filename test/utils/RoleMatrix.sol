// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test, Vm} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {Roles} from "../../src/interfaces/Roles.sol";

/// @title RoleMatrix — shared checks of the role matrix in design/roles.md (F1)
/// @notice For F1's own tests and for every later lane that builds an AccessControl contract (E, F3/F4) and for I1/I2.
///         Plain `AccessControl` is not enumerable, so the complete set of holders of a role is rebuilt from the
///         `RoleGranted` / `RoleRevoked` events (the same replay the monitor, G4, and the I2 script run off-chain).
///         Usage: call `vm.recordLogs()` before the first deployment, then `recordRoleLogs()` after every block of
///         role changes (it drains `vm.getRecordedLogs()` and keeps only role events), then the `assert*` checks.
/// @dev Every check has a `bool`-returning twin (`is*`) so negative cases can be tested without expecting a failed
///      assertion. Holder sets are small (≤ a few dozen); the replay is O(events × holders).
abstract contract RoleMatrix is Test {
    /// @notice One role event, in emission order.
    struct RoleEvent {
        address emitter;
        bytes32 role;
        address account;
        bool granted;
    }

    RoleEvent[] internal _roleEvents;

    bytes32 internal constant ADMIN_ROLE = 0x00;

    // ------------------------------------------------------------------ role ids

    /// @notice Every role id of the system, DEFAULT_ADMIN_ROLE first.
    function allRoles() internal pure returns (bytes32[6] memory r) {
        r = [
            ADMIN_ROLE,
            Roles.GUARDIAN_ROLE,
            Roles.KEEPER_ROLE,
            Roles.MONITOR_ROLE,
            Roles.ORACLE_SIGNER_ROLE,
            Roles.HEDGE_REPORTER_ROLE
        ];
    }

    // ------------------------------------------------------------------ event log

    /// @notice Drain `vm.getRecordedLogs()` and append its RoleGranted / RoleRevoked events. Other logs are dropped.
    function recordRoleLogs() internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory l = logs[i];
            if (l.topics.length != 4) continue;
            bool granted = l.topics[0] == IAccessControl.RoleGranted.selector;
            if (!granted && l.topics[0] != IAccessControl.RoleRevoked.selector) continue;
            _roleEvents.push(
                RoleEvent({
                    emitter: l.emitter,
                    role: l.topics[1],
                    account: address(uint160(uint256(l.topics[2]))),
                    granted: granted
                })
            );
        }
    }

    /// @notice Current holders of `role` on `target`, rebuilt from the recorded events (in grant order).
    function holdersOf(address target, bytes32 role) internal view returns (address[] memory holders) {
        address[] memory buf = new address[](_roleEvents.length);
        uint256 n;
        for (uint256 i; i < _roleEvents.length; ++i) {
            RoleEvent storage e = _roleEvents[i];
            if (e.emitter != target || e.role != role) continue;
            uint256 j;
            while (j < n && buf[j] != e.account) ++j;
            if (e.granted) {
                if (j == n) buf[n++] = e.account;
            } else if (j < n) {
                buf[j] = buf[n - 1];
                --n;
            }
        }
        holders = new address[](n);
        for (uint256 i; i < n; ++i) {
            holders[i] = buf[i];
        }
    }

    // ------------------------------------------------------------------ checks (bool)

    /// @notice True iff `timelock` is the only DEFAULT_ADMIN_ROLE holder on `target` (events and `hasRole` agree).
    function isSoleAdmin(address target, address timelock) internal view returns (bool) {
        address[] memory h = holdersOf(target, ADMIN_ROLE);
        return h.length == 1 && h[0] == timelock && IAccessControl(target).hasRole(ADMIN_ROLE, timelock);
    }

    /// @notice True iff GUARDIAN_ROLE on `target` is held by `guardianContract` alone and it has code (owner decision
    ///         2026-12-03: no EOA holds GUARDIAN_ROLE on the hook, strategy or vault). An empty holder set is false.
    function isGuardianContractOnly(address target, address guardianContract) internal view returns (bool) {
        address[] memory h = holdersOf(target, Roles.GUARDIAN_ROLE);
        return h.length == 1 && h[0] == guardianContract && guardianContract.code.length != 0
            && IAccessControl(target).hasRole(Roles.GUARDIAN_ROLE, guardianContract);
    }

    /// @notice True iff `getRoleAdmin(r) == DEFAULT_ADMIN_ROLE` for every role id of the system.
    function areRoleAdminsDefault(address target) internal view returns (bool) {
        bytes32[6] memory r = allRoles();
        for (uint256 i; i < r.length; ++i) {
            if (IAccessControl(target).getRoleAdmin(r[i]) != ADMIN_ROLE) return false;
        }
        return true;
    }

    /// @notice True iff `account` holds none of the system's roles on `target`.
    function holdsNoRole(address target, address account) internal view returns (bool) {
        bytes32[6] memory r = allRoles();
        for (uint256 i; i < r.length; ++i) {
            if (IAccessControl(target).hasRole(r[i], account)) return false;
        }
        return true;
    }

    // ------------------------------------------------------------------ assertions

    function assertSoleAdmin(address target, address timelock) internal view {
        assertTrue(isSoleAdmin(target, timelock), "DEFAULT_ADMIN_ROLE: timelock must be the only holder");
    }

    function assertGuardianIsContractOnly(address target, address guardianContract) internal view {
        assertTrue(isGuardianContractOnly(target, guardianContract), "GUARDIAN_ROLE: only the Guardian contract");
    }

    function assertRoleAdminsDefault(address target) internal view {
        assertTrue(areRoleAdminsDefault(target), "role admin must be DEFAULT_ADMIN_ROLE");
    }

    function assertHoldsNoRole(address target, address account) internal view {
        assertTrue(holdsNoRole(target, account), "account must hold no role");
    }

    /// @notice The post-handover checks of design/roles.md §6 step 7 on one contract.
    function assertHandedOver(address target, address deployer, address timelock) internal view {
        assertSoleAdmin(target, timelock);
        assertRoleAdminsDefault(target);
        assertHoldsNoRole(target, deployer);
    }

    // ------------------------------------------------------------------ actions

    /// @notice S1 steps 5–6 on one contract: the deployer grants DEFAULT_ADMIN_ROLE to the timelock, then renounces.
    function handOver(address target, address deployer, address timelock) internal {
        vm.startPrank(deployer);
        IAccessControl(target).grantRole(ADMIN_ROLE, timelock);
        IAccessControl(target).renounceRole(ADMIN_ROLE, deployer);
        vm.stopPrank();
    }

    /// @notice Expect the next call to revert with OZ's AccessControlUnauthorizedAccount(account, role).
    function expectUnauthorized(address account, bytes32 role) internal {
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, account, role));
    }

    /// @notice Assert that `caller` calling `target` with `data` reverts AccessControlUnauthorizedAccount(caller, role).
    function assertCallUnauthorized(address target, bytes memory data, address caller, bytes32 role) internal {
        expectUnauthorized(caller, role);
        vm.prank(caller);
        (bool ok,) = target.call(data);
        // expectRevert turns a matching revert into ok == true; a non-matching outcome fails inside the cheatcode.
        assertTrue(ok, "expected AccessControlUnauthorizedAccount");
    }
}
