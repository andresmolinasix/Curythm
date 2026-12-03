// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

/// @title TimelockOps — schedule → wait → execute helpers for an OpenZeppelin TimelockController (F2)
/// @notice For F2's tests and for E, F3/F4, I1 and I2: every parameter change in those tests should go through
///         `tlRun` (or the schedule/execute pair) so the timelock delay is part of the test, not pranked around.
///         Set `tl`, `tlProposer` and `tlExecutor` before use. Each scheduled operation gets a fresh salt, so the same
///         call can be scheduled twice.
/// @dev No predecessor support (v1 governance does not chain operations). `tlRun*` warps time forward by the current
///      `getMinDelay()`: tests that depend on oracle freshness must refresh the oracle after it.
abstract contract TimelockOps is Test {
    TimelockController internal tl;
    address internal tlProposer;
    address internal tlExecutor;

    uint256 private _tlSaltNonce;

    /// @notice A scheduled single call, as needed to execute or cancel it.
    struct Op {
        address target;
        bytes data;
        bytes32 salt;
        bytes32 id;
    }

    /// @notice A scheduled batch.
    struct BatchOp {
        address[] targets;
        uint256[] values;
        bytes[] payloads;
        bytes32 salt;
        bytes32 id;
    }

    // ------------------------------------------------------------------ single calls

    /// @notice `tlProposer` schedules `target.call(data)` with the minimum delay.
    function tlSchedule(address target, bytes memory data) internal returns (Op memory op) {
        op = Op({target: target, data: data, salt: _nextSalt(), id: bytes32(0)});
        op.id = tl.hashOperation(target, 0, data, bytes32(0), op.salt);
        uint256 delay = tl.getMinDelay(); // read before the prank: an argument call would consume it
        vm.prank(tlProposer);
        tl.schedule(target, 0, data, bytes32(0), op.salt, delay);
    }

    /// @notice `tlExecutor` executes `op` (no time warp; the caller decides when).
    function tlExecute(Op memory op) internal {
        vm.prank(tlExecutor);
        tl.execute(op.target, 0, op.data, bytes32(0), op.salt);
    }

    /// @notice Schedule, warp by the minimum delay, execute.
    function tlRun(address target, bytes memory data) internal returns (Op memory op) {
        op = tlSchedule(target, data);
        vm.warp(block.timestamp + tl.getMinDelay());
        tlExecute(op);
    }

    /// @notice Schedule, warp by the minimum delay, and expect the execution to revert with exactly `revertData`
    ///         (the timelock bubbles the target's revert data). The operation stays scheduled and Ready.
    function tlRunExpectRevert(address target, bytes memory data, bytes memory revertData)
        internal
        returns (Op memory op)
    {
        op = tlSchedule(target, data);
        vm.warp(block.timestamp + tl.getMinDelay());
        vm.expectRevert(revertData);
        tlExecute(op);
    }

    // ------------------------------------------------------------------ batches

    function tlScheduleBatch(address[] memory targets, bytes[] memory payloads) internal returns (BatchOp memory op) {
        op.targets = targets;
        op.values = new uint256[](targets.length);
        op.payloads = payloads;
        op.salt = _nextSalt();
        op.id = tl.hashOperationBatch(targets, op.values, payloads, bytes32(0), op.salt);
        uint256 delay = tl.getMinDelay();
        vm.prank(tlProposer);
        tl.scheduleBatch(targets, op.values, payloads, bytes32(0), op.salt, delay);
    }

    function tlExecuteBatch(BatchOp memory op) internal {
        vm.prank(tlExecutor);
        tl.executeBatch(op.targets, op.values, op.payloads, bytes32(0), op.salt);
    }

    function tlRunBatch(address[] memory targets, bytes[] memory payloads) internal returns (BatchOp memory op) {
        op = tlScheduleBatch(targets, payloads);
        vm.warp(block.timestamp + tl.getMinDelay());
        tlExecuteBatch(op);
    }

    // ------------------------------------------------------------------ state

    /// @notice `expected` as the bitmap TimelockUnexpectedOperationState carries (OZ `_encodeStateBitmap`).
    function tlStateBitmap(TimelockController.OperationState expected) internal pure returns (bytes32) {
        return bytes32(1 << uint8(expected));
    }

    /// @notice Revert data of a call on an operation in the wrong state (e.g. executing before it is ready).
    function tlUnexpectedState(bytes32 id, TimelockController.OperationState expected)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeWithSelector(
            TimelockController.TimelockUnexpectedOperationState.selector, id, tlStateBitmap(expected)
        );
    }

    function _nextSalt() private returns (bytes32) {
        return keccak256(abi.encode("TimelockOps", ++_tlSaltNonce));
    }
}
