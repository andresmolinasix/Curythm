// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import {CuratedTimelock} from "../../src/CuratedTimelock.sol";

import {RoleMatrix} from "../utils/RoleMatrix.sol";
import {TimelockOps} from "../utils/TimelockOps.sol";

/// @notice F2: CuratedTimelock's delay bounds [48 h, 14 d] (constructor and updateDelay, both edges and just beyond),
///         its role setup (no admin but itself; explicit cancellers) and the caller-before-bounds order.
contract CuratedTimelockTest is RoleMatrix, TimelockOps {
    uint256 internal constant MIN = 48 hours;
    uint256 internal constant MAX = 14 days;

    address internal gov = makeAddr("govMultisig");
    address internal guardianMs = makeAddr("guardianMultisig");

    CuratedTimelock internal ctl;

    function setUp() public {
        vm.recordLogs();
        ctl = _deploy(MIN);
        recordRoleLogs();
        tl = ctl;
        tlProposer = gov;
        tlExecutor = gov;
    }

    // ================================================================== constants

    function test_bounds_constants() public view {
        assertEq(ctl.MIN_DELAY(), 48 hours);
        assertEq(ctl.MAX_DELAY(), 14 days);
    }

    // ================================================================== constructor

    function test_constructor_atMin() public {
        assertEq(_deploy(MIN).getMinDelay(), MIN);
    }

    function test_constructor_atMax() public {
        assertEq(_deploy(MAX).getMinDelay(), MAX);
    }

    function test_constructor_justBelowMin_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(CuratedTimelock.CuratedTimelock__DelayOutOfBounds.selector, MIN - 1));
        _deploy(MIN - 1);
    }

    function test_constructor_justAboveMax_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(CuratedTimelock.CuratedTimelock__DelayOutOfBounds.selector, MAX + 1));
        _deploy(MAX + 1);
    }

    function test_constructor_zero_reverts() public {
        vm.expectRevert(abi.encodeWithSelector(CuratedTimelock.CuratedTimelock__DelayOutOfBounds.selector, 0));
        _deploy(0);
    }

    function testFuzz_constructor_bounds(uint256 delay) public {
        delay = bound(delay, 0, 2 * MAX);
        if (delay < MIN || delay > MAX) {
            vm.expectRevert(abi.encodeWithSelector(CuratedTimelock.CuratedTimelock__DelayOutOfBounds.selector, delay));
            _deploy(delay);
        } else {
            assertEq(_deploy(delay).getMinDelay(), delay);
        }
    }

    // ================================================================== roles at construction

    function test_roles_selfAdministeredWithCancellers() public view {
        assertSoleAdmin(address(ctl), address(ctl));
        assertHoldsNoRole(address(ctl), address(this));
        assertTrue(ctl.hasRole(ctl.PROPOSER_ROLE(), gov));
        assertTrue(ctl.hasRole(ctl.EXECUTOR_ROLE(), gov));
        assertTrue(ctl.hasRole(ctl.CANCELLER_ROLE(), gov), "proposers cancel (OZ)");
        assertTrue(ctl.hasRole(ctl.CANCELLER_ROLE(), guardianMs), "explicit canceller");
        assertFalse(ctl.hasRole(ctl.PROPOSER_ROLE(), guardianMs));
        assertFalse(ctl.hasRole(ctl.EXECUTOR_ROLE(), guardianMs));
        assertFalse(ctl.hasRole(ctl.EXECUTOR_ROLE(), address(0)), "execution not open");
        assertEq(holdersOf(address(ctl), ctl.PROPOSER_ROLE()).length, 1);
        assertEq(holdersOf(address(ctl), ctl.EXECUTOR_ROLE()).length, 1);
        assertEq(holdersOf(address(ctl), ctl.CANCELLER_ROLE()).length, 2);
    }

    function test_constructor_noExtraCancellers() public {
        CuratedTimelock t = new CuratedTimelock(MIN, _one(gov), _one(gov), new address[](0));
        assertTrue(t.hasRole(t.CANCELLER_ROLE(), gov));
        assertFalse(t.hasRole(t.CANCELLER_ROLE(), guardianMs));
    }

    // ================================================================== updateDelay (through its own op)

    function test_updateDelay_toMin() public {
        _setDelay(MAX);
        _setDelay(MIN);
        assertEq(ctl.getMinDelay(), MIN);
    }

    function test_updateDelay_toMax() public {
        _setDelay(MAX);
        assertEq(ctl.getMinDelay(), MAX);
    }

    function test_updateDelay_justBelowMin_reverts() public {
        _setDelayExpectRevert(MIN - 1);
    }

    function test_updateDelay_justAboveMax_reverts() public {
        _setDelayExpectRevert(MAX + 1);
    }

    function test_updateDelay_zero_reverts() public {
        _setDelayExpectRevert(0);
    }

    function testFuzz_updateDelay_bounds(uint256 delay) public {
        delay = bound(delay, 0, 2 * MAX);
        if (delay < MIN || delay > MAX) _setDelayExpectRevert(delay);
        else _setDelay(delay);
    }

    /// @notice A direct call is rejected for the caller before the value is looked at, in or out of bounds.
    function testFuzz_updateDelay_direct_unauthorizedFirst(address caller, uint256 delay) public {
        vm.assume(caller != address(ctl));
        vm.expectRevert(abi.encodeWithSelector(TimelockController.TimelockUnauthorizedCaller.selector, caller));
        vm.prank(caller);
        ctl.updateDelay(delay);
    }

    /// @notice A longer delay than minDelay may still be chosen per operation (scheduling above MAX is allowed: it only
    ///         makes that one change slower).
    function test_schedule_aboveMax_allowed() public {
        vm.prank(gov);
        ctl.schedule(address(ctl), 0, "", bytes32(0), bytes32(0), MAX + 1);
    }

    // ================================================================== helpers

    function _deploy(uint256 delay) internal returns (CuratedTimelock) {
        return new CuratedTimelock(delay, _one(gov), _one(gov), _one(guardianMs));
    }

    function _one(address a) internal pure returns (address[] memory arr) {
        arr = new address[](1);
        arr[0] = a;
    }

    function _setDelay(uint256 d) internal {
        tlRun(address(ctl), abi.encodeCall(TimelockController.updateDelay, (d)));
        assertEq(ctl.getMinDelay(), d);
    }

    function _setDelayExpectRevert(uint256 d) internal {
        uint256 before = ctl.getMinDelay();
        tlRunExpectRevert(
            address(ctl),
            abi.encodeCall(TimelockController.updateDelay, (d)),
            abi.encodeWithSelector(CuratedTimelock.CuratedTimelock__DelayOutOfBounds.selector, d)
        );
        assertEq(ctl.getMinDelay(), before);
    }
}
