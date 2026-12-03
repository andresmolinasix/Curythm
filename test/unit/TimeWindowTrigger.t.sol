// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {LastMove, OracleState, TRIGGER_RETURN_LENGTH, WAD} from "../../src/interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";

/// @dev Exposes SafeCall so the trigger can be called the way the hook will call it.
contract TriggerCaller {
    function call(address target, uint256 gasCap, bytes memory data) external view returns (bool ok, bytes memory) {
        return SafeCall.staticcallExact(target, gasCap, data, TRIGGER_RETURN_LENGTH);
    }
}

contract TimeWindowTriggerTest is Test {
    uint256 internal constant NOW = 1_800_000_000;
    uint256 internal constant W = 12;
    uint256 internal constant MOVE = 5;
    uint256 internal constant K = 2e18;

    address internal admin = makeAddr("timelock");
    TimeWindowTrigger internal trigger;

    function setUp() public {
        vm.warp(NOW);
        trigger = new TimeWindowTrigger(admin, W, MOVE, K);
    }

    function _state(uint256 moveTs, int256 direction, uint256 sizeBps) internal pure returns (OracleState memory s) {
        s.price = 3_000e18;
        s.sqrtPriceX96 = 1;
        s.timestamp = NOW;
        s.lastMove = LastMove({timestamp: moveTs, direction: direction, sizeBps: sizeBps});
    }

    function _m(bool zeroForOne, uint256 moveTs, int256 direction, uint256 sizeBps) internal view returns (uint256) {
        return trigger.multiplier(zeroForOne, -1e18, 1, _state(moveTs, direction, sizeBps));
    }

    // ================================================================== truth table

    /// @dev Exhaustive: direction × zeroForOne × age × size, each axis with an explicit expected column.
    function test_truthTable_directionAgeSize() public view {
        // Directions and whether each one is "with the swap" for an ETH sell (zeroForOne) and an ETH buy.
        int256[7] memory dirs = [int256(1), -1, 0, 2, -2, type(int256).max, type(int256).min];
        bool[7] memory withSell = [false, true, false, false, false, false, false];
        bool[7] memory withBuy = [true, false, false, false, false, false, false];

        uint256 rows;
        for (uint256 d; d < dirs.length; ++d) {
            rows += _checkAgesAndSizes(dirs[d], true, withSell[d]);
            rows += _checkAgesAndSizes(dirs[d], false, withBuy[d]);
        }
        assertEq(rows, 7 * 2 * 8 * 5);
    }

    /// @dev Ages × sizes for one (direction, side) pair. Split out to stay under the stack limit in the
    ///      non-via-IR coverage build.
    function _checkAgesAndSizes(int256 dir, bool zeroForOne, bool with_) internal view returns (uint256 rows) {
        // labels: never, future, age 0, age 1, age W-1, age W, age W+1, very old
        uint256[8] memory moveTs = [uint256(0), NOW + 2, NOW, NOW - 1, NOW - (W - 1), NOW - W, NOW - (W + 1), 1];
        bool[8] memory ageOk = [false, true, true, true, true, true, false, false];
        uint256[5] memory sizes = [uint256(0), MOVE - 1, MOVE, MOVE + 1, type(uint256).max];
        bool[5] memory sizeOk = [false, false, false, true, true];

        for (uint256 a; a < moveTs.length; ++a) {
            for (uint256 s; s < sizes.length; ++s) {
                uint256 expected = (with_ && ageOk[a] && sizeOk[s]) ? K : WAD;
                assertEq(
                    _m(zeroForOne, moveTs[a], dir, sizes[s]),
                    expected,
                    string.concat("dir=", vm.toString(dir), " a=", vm.toString(a), " s=", vm.toString(s))
                );
                ++rows;
            }
        }
    }

    // ================================================================== named rows (readable spot checks)

    function test_upMove_ethBuy_surcharged() public view {
        assertEq(_m(false, NOW - 3, 1, 6), K);
    }

    function test_upMove_ethSell_base() public view {
        assertEq(_m(true, NOW - 3, 1, 6), WAD);
    }

    function test_downMove_ethSell_surcharged() public view {
        assertEq(_m(true, NOW - 3, -1, 6), K);
    }

    function test_downMove_ethBuy_base() public view {
        assertEq(_m(false, NOW - 3, -1, 6), WAD);
    }

    function test_ageExactlyW_surcharged() public view {
        assertEq(_m(false, NOW - W, 1, 6), K);
    }

    function test_ageWPlusOne_base() public view {
        assertEq(_m(false, NOW - W - 1, 1, 6), WAD);
    }

    function test_sizeEqualToMoveBps_base() public view {
        assertEq(_m(false, NOW, 1, MOVE), WAD);
    }

    function test_noMoveRecorded_base() public view {
        assertEq(_m(false, 0, 0, 0), WAD);
        assertEq(_m(false, 0, 1, 100), WAD); // direction set but no timestamp
    }

    function test_futureMoveTimestamp_countsAsAgeZero() public view {
        assertEq(_m(false, type(uint256).max, 1, 6), K);
    }

    function test_ignoresAmountAndPoolPrice() public view {
        OracleState memory s = _state(NOW - 1, 1, 6);
        assertEq(trigger.multiplier(false, type(int256).min, type(uint160).max, s), K);
        assertEq(trigger.multiplier(false, type(int256).max, 0, s), K);
        assertEq(trigger.multiplier(false, 0, 1, s), K);
    }

    function test_parametersApply() public {
        vm.startPrank(admin);
        trigger.setWindow(2);
        trigger.setMoveBps(10);
        trigger.setMultiplier(1.5e18);
        vm.stopPrank();
        assertEq(_m(false, NOW - 2, 1, 11), 1.5e18);
        assertEq(_m(false, NOW - 3, 1, 11), WAD);
        assertEq(_m(false, NOW - 2, 1, 10), WAD);
    }

    function test_kOfOne_neverSurcharges() public {
        vm.prank(admin);
        trigger.setMultiplier(WAD);
        assertEq(_m(false, NOW, 1, 100), WAD);
    }

    // ================================================================== hook call path

    function test_safeCall_returns32Bytes_andDecodes() public {
        TriggerCaller caller = new TriggerCaller();
        bytes memory data =
            abi.encodeCall(IToxicityTrigger.multiplier, (false, int256(-1e18), uint160(1), _state(NOW - 1, 1, 6)));
        (bool ok, bytes memory ret) = caller.call(address(trigger), 30_000, data);
        assertTrue(ok);
        assertEq(ret.length, TRIGGER_RETURN_LENGTH);
        assertEq(abi.decode(ret, (uint256)), K);
    }

    /// @dev Bounded gas: the worst case (all checks pass, cold slot) stays far below the provisional 30k triggerGas.
    function test_multiplierGas_worstCaseBounded() public {
        TimeWindowTrigger fresh = new TimeWindowTrigger(admin, W, MOVE, K);
        OracleState memory s = _state(NOW - 1, 1, 6);
        uint256 g = gasleft();
        fresh.multiplier(false, -1, 1, s);
        uint256 used = g - gasleft();
        emit log_named_uint("multiplier gas (cold)", used);
        assertLt(used, 10_000);
    }

    // ================================================================== constructor and setters

    function test_constructor_setsDefaultsAndAdmin() public view {
        assertEq(trigger.window(), W);
        assertEq(trigger.moveBps(), MOVE);
        assertEq(trigger.kWad(), K);
        assertTrue(trigger.hasRole(trigger.DEFAULT_ADMIN_ROLE(), admin));
        assertEq(trigger.DEFAULT_WINDOW(), 12);
        assertEq(trigger.DEFAULT_MOVE_BPS(), 5);
        assertEq(trigger.DEFAULT_K_WAD(), 2e18);
    }

    function test_constructor_emitsEvents() public {
        vm.expectEmit();
        emit TimeWindowTrigger.WindowSet(5);
        vm.expectEmit();
        emit TimeWindowTrigger.MoveBpsSet(7);
        vm.expectEmit();
        emit TimeWindowTrigger.MultiplierSet(1.25e18);
        new TimeWindowTrigger(admin, 5, 7, 1.25e18);
    }

    function test_constructor_rejectsZeroAdmin() public {
        vm.expectRevert(TimeWindowTrigger.TimeWindowTrigger__ZeroAdmin.selector);
        new TimeWindowTrigger(address(0), W, MOVE, K);
    }

    function test_constructor_rejectsOutOfBounds() public {
        vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidWindow.selector, 3));
        new TimeWindowTrigger(admin, 3, MOVE, K);
        vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMoveBps.selector, 0));
        new TimeWindowTrigger(admin, W, 0, K);
        vm.expectRevert(
            abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMultiplier.selector, 2e18 + 1)
        );
        new TimeWindowTrigger(admin, W, MOVE, 2e18 + 1);
    }

    function test_allowedWindows() public view {
        for (uint256 w; w <= 20; ++w) {
            assertEq(trigger.isAllowedWindow(w), w == 1 || w == 2 || w == 5 || w == 12);
        }
    }

    function test_setters_onlyAdmin() public {
        address eve = makeAddr("eve");
        bytes32 role = trigger.DEFAULT_ADMIN_ROLE();
        bytes memory err = abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, eve, role);
        vm.startPrank(eve);
        vm.expectRevert(err);
        trigger.setWindow(5);
        vm.expectRevert(err);
        trigger.setMoveBps(6);
        vm.expectRevert(err);
        trigger.setMultiplier(1.5e18);
        vm.stopPrank();
    }

    function test_setters_emitAndStore() public {
        vm.startPrank(admin);
        vm.expectEmit(address(trigger));
        emit TimeWindowTrigger.WindowSet(1);
        trigger.setWindow(1);
        vm.expectEmit(address(trigger));
        emit TimeWindowTrigger.MoveBpsSet(10_000);
        trigger.setMoveBps(10_000);
        vm.expectEmit(address(trigger));
        emit TimeWindowTrigger.MultiplierSet(1e18);
        trigger.setMultiplier(1e18);
        vm.stopPrank();
        assertEq(trigger.window(), 1);
        assertEq(trigger.moveBps(), 10_000);
        assertEq(trigger.kWad(), 1e18);
    }

    function test_setters_rejectOutOfBounds() public {
        vm.startPrank(admin);
        vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidWindow.selector, 0));
        trigger.setWindow(0);
        vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidWindow.selector, 13));
        trigger.setWindow(13);
        vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMoveBps.selector, 10_001));
        trigger.setMoveBps(10_001);
        vm.expectRevert(
            abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMultiplier.selector, WAD - 1)
        );
        trigger.setMultiplier(WAD - 1);
        vm.stopPrank();
    }

    function test_supportsInterface() public view {
        assertTrue(trigger.supportsInterface(type(IAccessControl).interfaceId));
    }
}
