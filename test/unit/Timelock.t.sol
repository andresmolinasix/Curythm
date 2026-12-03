// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {GovernanceFixtures} from "../utils/GovernanceFixtures.sol";

/// @notice F2: no bypass of the timelock (design/timelock.md §3). Every built contract is administered by the
///         CuratedTimelock with the owner's values (GovernanceFixtures); each route to a parameter or a role other
///         than schedule → wait minDelay → execute is shown to revert.
contract TimelockTest is GovernanceFixtures {
    /// @dev A representative parameter change: TimeWindowTrigger W 12 → 5.
    bytes internal setW5;

    function setUp() public {
        deployGovernance();
        setW5 = abi.encodeCall(TimeWindowTrigger.setWindow, (5));
    }

    // ================================================================== setup / handover

    function test_setup_everyContractHandedToTimelock() public view {
        for (uint256 i; i < targets.length; ++i) {
            assertHandedOver(targets[i], deployer, address(tl));
        }
    }

    function test_setup_timelockSelfAdministered() public view {
        assertSoleAdmin(address(tl), address(tl));
        assertHoldsNoRole(address(tl), deployer);
        assertFalse(tl.hasRole(tl.PROPOSER_ROLE(), deployer));
        assertFalse(tl.hasRole(tl.EXECUTOR_ROLE(), deployer));
        assertFalse(tl.hasRole(tl.CANCELLER_ROLE(), deployer));
        assertEq(tl.getRoleAdmin(tl.PROPOSER_ROLE()), ADMIN_ROLE);
        assertEq(tl.getRoleAdmin(tl.EXECUTOR_ROLE()), ADMIN_ROLE);
        assertEq(tl.getRoleAdmin(tl.CANCELLER_ROLE()), ADMIN_ROLE);
        assertEq(tl.getMinDelay(), TL_DELAY);
    }

    /// @notice Holder sets on the timelock as configured (event replay): no executor role opened to everyone.
    function test_setup_timelockRoleHolders() public view {
        address[] memory p = holdersOf(address(tl), tl.PROPOSER_ROLE());
        address[] memory e = holdersOf(address(tl), tl.EXECUTOR_ROLE());
        address[] memory c = holdersOf(address(tl), tl.CANCELLER_ROLE());
        assertEq(p.length, 1);
        assertEq(p[0], govMultisig);
        assertEq(e.length, 1);
        assertEq(e[0], govMultisig);
        assertEq(c.length, 2);
        assertFalse(tl.hasRole(tl.EXECUTOR_ROLE(), address(0)), "executor not open");
    }

    // ================================================================== the happy path

    function test_paramChange_throughTimelock() public {
        Op memory op = tlSchedule(address(twTrigger), setW5);
        assertEq(tl.getTimestamp(op.id), block.timestamp + TL_DELAY, "visible for the whole delay");
        vm.warp(block.timestamp + TL_DELAY);
        tlExecute(op);
        assertEq(twTrigger.window(), 5);
        assertTrue(tl.isOperationDone(op.id));
    }

    function test_everyAdminCall_executesThroughTimelock() public {
        AdminCall[] memory calls = adminCalls();
        for (uint256 i; i < calls.length; ++i) {
            tlRun(calls[i].target, calls[i].data);
        }
    }

    // ================================================================== direct calls

    /// @notice Every setter rejects every caller except the timelock: the multisigs, the Guardian contract, the
    ///         monitor, a keeper, a signer, the reporter, the deployer, and any fuzzed address.
    function testFuzz_directSetters_rejectEveryoneButTimelock(address caller) public {
        vm.assume(caller != address(tl));
        _assertDirectCallsRejected(caller);
    }

    function test_directSetters_rejectNamedActors() public {
        address[9] memory actors = [
            govMultisig,
            guardianMultisig,
            address(guardianContract),
            monitor,
            keeper,
            signers[0],
            reporter,
            deployer,
            address(strategy)
        ];
        for (uint256 i; i < actors.length; ++i) {
            _assertDirectCallsRejected(actors[i]);
        }
    }

    // ================================================================== delay

    function testFuzz_execute_beforeReady_reverts(uint256 wait) public {
        wait = bound(wait, 0, TL_DELAY - 1);
        Op memory op = tlSchedule(address(twTrigger), setW5);
        vm.warp(block.timestamp + wait);
        vm.expectRevert(tlUnexpectedState(op.id, TimelockController.OperationState.Ready));
        tlExecute(op);
        assertEq(twTrigger.window(), 12);
    }

    function testFuzz_schedule_belowMinDelay_reverts(uint256 delay) public {
        delay = bound(delay, 0, TL_DELAY - 1);
        vm.expectRevert(abi.encodeWithSelector(TimelockController.TimelockInsufficientDelay.selector, delay, TL_DELAY));
        vm.prank(govMultisig);
        tl.schedule(address(twTrigger), 0, setW5, bytes32(0), bytes32(0), delay);
    }

    function testFuzz_updateDelay_direct_reverts(address caller, uint256 newDelay) public {
        vm.assume(caller != address(tl));
        vm.expectRevert(abi.encodeWithSelector(TimelockController.TimelockUnauthorizedCaller.selector, caller));
        vm.prank(caller);
        tl.updateDelay(newDelay);
        assertEq(tl.getMinDelay(), TL_DELAY);
    }

    /// @notice Changing the delay is itself a delayed operation (the current delay applies); bounds in
    ///         test/unit/CuratedTimelock.t.sol.
    function test_updateDelay_onlyThroughOwnOp() public {
        Op memory op = tlSchedule(address(tl), abi.encodeCall(TimelockController.updateDelay, (72 hours)));
        vm.warp(block.timestamp + TL_DELAY - 1);
        vm.expectRevert(tlUnexpectedState(op.id, TimelockController.OperationState.Ready));
        tlExecute(op);
        vm.warp(block.timestamp + 1);
        tlExecute(op);
        assertEq(tl.getMinDelay(), 72 hours);
    }

    // ================================================================== who may schedule / execute / cancel

    function testFuzz_schedule_nonProposer_reverts(address caller) public {
        vm.assume(caller != govMultisig);
        expectUnauthorized(caller, tl.PROPOSER_ROLE());
        vm.prank(caller);
        tl.schedule(address(twTrigger), 0, setW5, bytes32(0), bytes32(0), TL_DELAY);
    }

    function testFuzz_execute_nonExecutor_reverts(address caller) public {
        vm.assume(caller != govMultisig);
        Op memory op = tlSchedule(address(twTrigger), setW5);
        vm.warp(block.timestamp + TL_DELAY);
        expectUnauthorized(caller, tl.EXECUTOR_ROLE());
        vm.prank(caller);
        tl.execute(op.target, 0, op.data, bytes32(0), op.salt);
        assertEq(twTrigger.window(), 12);
    }

    function testFuzz_cancel_nonCanceller_reverts(address caller) public {
        vm.assume(caller != govMultisig && caller != guardianMultisig);
        Op memory op = tlSchedule(address(twTrigger), setW5);
        expectUnauthorized(caller, tl.CANCELLER_ROLE());
        vm.prank(caller);
        tl.cancel(op.id);
        assertTrue(tl.isOperationPending(op.id));
    }

    /// @notice T29: the guardian multisig (canceller only) can veto an in-flight proposal but cannot schedule or
    ///         execute anything.
    function test_guardianMultisig_canCancel_cannotScheduleOrExecute() public {
        expectUnauthorized(guardianMultisig, tl.PROPOSER_ROLE());
        vm.prank(guardianMultisig);
        tl.schedule(address(twTrigger), 0, setW5, bytes32(0), bytes32(0), TL_DELAY);

        Op memory op = tlSchedule(address(twTrigger), setW5);
        vm.warp(block.timestamp + TL_DELAY);
        expectUnauthorized(guardianMultisig, tl.EXECUTOR_ROLE());
        vm.prank(guardianMultisig);
        tl.execute(op.target, 0, op.data, bytes32(0), op.salt);

        vm.prank(guardianMultisig);
        tl.cancel(op.id);
        assertFalse(tl.isOperation(op.id), "vetoed");
        assertEq(twTrigger.window(), 12);
    }

    function test_cancelled_cannotExecute() public {
        Op memory op = tlSchedule(address(twTrigger), setW5);
        vm.prank(guardianMultisig);
        tl.cancel(op.id);
        vm.warp(block.timestamp + TL_DELAY);
        vm.expectRevert(tlUnexpectedState(op.id, TimelockController.OperationState.Ready));
        tlExecute(op);
        assertEq(twTrigger.window(), 12);
    }

    function test_executed_cannotReplay() public {
        Op memory op = tlRun(address(twTrigger), setW5);
        tlRun(address(twTrigger), abi.encodeCall(TimeWindowTrigger.setWindow, (12)));
        vm.expectRevert(tlUnexpectedState(op.id, TimelockController.OperationState.Ready));
        tlExecute(op);
        assertEq(twTrigger.window(), 12);
    }

    function test_done_cannotCancel() public {
        Op memory op = tlRun(address(twTrigger), setW5);
        vm.expectRevert(
            abi.encodeWithSelector(
                TimelockController.TimelockUnexpectedOperationState.selector,
                op.id,
                tlStateBitmap(TimelockController.OperationState.Waiting)
                    | tlStateBitmap(TimelockController.OperationState.Ready)
            )
        );
        vm.prank(govMultisig);
        tl.cancel(op.id);
    }

    // ================================================================== roles

    /// @notice No one grants or revokes a role on the timelock outside a delayed op, the timelock's own roles included.
    function testFuzz_timelockRoles_onlyThroughOwnOp(address caller, address account, uint8 roleIdx) public {
        vm.assume(caller != address(tl));
        bytes32[4] memory r = [ADMIN_ROLE, tl.PROPOSER_ROLE(), tl.EXECUTOR_ROLE(), tl.CANCELLER_ROLE()];
        bytes32 role = r[roleIdx % 4];
        expectUnauthorized(caller, ADMIN_ROLE);
        vm.prank(caller);
        tl.grantRole(role, account);
        expectUnauthorized(caller, ADMIN_ROLE);
        vm.prank(caller);
        tl.revokeRole(role, account);
    }

    /// @notice Granting a role on a target (e.g. a second admin) is a parameter change like any other: delayed.
    function test_roleGrantOnTarget_isDelayed() public {
        address newAdmin = makeAddr("newAdmin");
        Op memory op =
            tlSchedule(address(curatedHook), abi.encodeCall(IAccessControl.grantRole, (ADMIN_ROLE, newAdmin)));
        vm.warp(block.timestamp + TL_DELAY - 1);
        vm.expectRevert(tlUnexpectedState(op.id, TimelockController.OperationState.Ready));
        tlExecute(op);
        assertFalse(curatedHook.hasRole(ADMIN_ROLE, newAdmin));
        vm.warp(block.timestamp + 1);
        tlExecute(op);
        recordRoleLogs();
        assertFalse(isSoleAdmin(address(curatedHook), address(tl)), "RoleMatrix sees the second admin");
    }

    /// @notice The proposer cannot shortcut the delay by scheduling a grant of EXECUTOR or PROPOSER to itself or a
    ///         stranger: the grant is itself delayed and visible for the whole delay.
    function test_proposer_cannotSelfEscalateFaster() public {
        address stranger = makeAddr("stranger");
        Op memory op = tlSchedule(address(tl), abi.encodeCall(IAccessControl.grantRole, (tl.EXECUTOR_ROLE(), stranger)));
        vm.warp(block.timestamp + TL_DELAY - 1);
        vm.expectRevert(tlUnexpectedState(op.id, TimelockController.OperationState.Ready));
        tlExecute(op);
        assertFalse(tl.hasRole(tl.EXECUTOR_ROLE(), stranger));
    }

    /// @notice Regression (invariant run, 2026-12-03; a handler-model gap, not a bypass): the governance multisig
    ///         schedules "grant DEFAULT_ADMIN_ROLE on the trigger to itself", executes it after the delay, then calls
    ///         the trigger directly. The direct call succeeds only because the grant went through the full delay; the
    ///         second admin is visible to RoleMatrix (and to G4) from the RoleGranted event.
    function test_regression_delayedAdminGrant_thenDirectCall_20261203() public {
        bytes memory grant = abi.encodeCall(IAccessControl.grantRole, (ADMIN_ROLE, govMultisig));
        Op memory op = tlSchedule(address(twTrigger), grant);
        expectUnauthorized(govMultisig, ADMIN_ROLE);
        vm.prank(govMultisig);
        twTrigger.setWindow(5);
        vm.warp(block.timestamp + TL_DELAY);
        tlExecute(op);
        vm.prank(govMultisig);
        twTrigger.setWindow(5);
        assertEq(twTrigger.window(), 5);
        recordRoleLogs();
        assertFalse(isSoleAdmin(address(twTrigger), address(tl)));
    }

    // ================================================================== batches

    /// @notice A batch with one out-of-range call reverts as a whole: the valid call is not applied and the batch
    ///         stays Ready (it can never succeed until the state changes).
    function test_batch_oneOutOfRange_revertsAtomically() public {
        address[] memory t = new address[](2);
        bytes[] memory d = new bytes[](2);
        t[0] = address(twTrigger);
        d[0] = setW5;
        t[1] = address(twTrigger);
        d[1] = abi.encodeCall(TimeWindowTrigger.setMoveBps, (51));
        BatchOp memory op = tlScheduleBatch(t, d);
        vm.warp(block.timestamp + TL_DELAY);
        vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMoveBps.selector, 51));
        tlExecuteBatch(op);
        assertEq(twTrigger.window(), 12, "first call rolled back");
        assertTrue(tl.isOperationReady(op.id));
    }

    // ================================================================== guardian levers are not a timelock bypass

    /// @notice The guardian levers on the hook only tighten (pre-D5 rule); the Guardian contract cannot reach any
    ///         timelock-only setter (covered by `test_directSetters_rejectNamedActors`).
    function test_guardianContract_cannotScheduleOnTimelock() public {
        expectUnauthorized(address(guardianContract), tl.PROPOSER_ROLE());
        vm.prank(address(guardianContract));
        tl.schedule(address(twTrigger), 0, setW5, bytes32(0), bytes32(0), TL_DELAY);
        assertFalse(curatedHook.hasRole(ADMIN_ROLE, address(guardianContract)));
        assertTrue(curatedHook.hasRole(Roles.GUARDIAN_ROLE, address(guardianContract)));
    }

    // ================================================================== helpers

    function _assertDirectCallsRejected(address caller) internal {
        AdminCall[] memory calls = adminCalls();
        for (uint256 i; i < calls.length; ++i) {
            assertCallUnauthorized(calls[i].target, calls[i].data, caller, ADMIN_ROLE);
        }
    }
}
