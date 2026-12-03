// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {CounterMoveDiscount} from "../../src/CounterMoveDiscount.sol";
import {LastMove, OracleState, WAD} from "../../src/interfaces/CuratedTypes.sol";

contract CounterMoveDiscountTest is Test {
    uint256 internal constant NOW = 1_800_000_000;
    uint256 internal constant W = 12;
    uint256 internal constant MOVE = 5;
    uint256 internal constant DISC = 0.9e18;

    address internal admin = makeAddr("timelock");
    CounterMoveDiscount internal trigger;

    function setUp() public {
        vm.warp(NOW);
        trigger = new CounterMoveDiscount(admin);
        vm.startPrank(admin);
        trigger.setEnabled(true);
        trigger.setDiscount(DISC);
        vm.stopPrank();
    }

    function _m(bool zeroForOne, uint256 ts, int256 dir, uint256 size) internal view returns (uint256) {
        OracleState memory o;
        o.price = 3_000e18;
        o.timestamp = NOW;
        o.lastMove = LastMove(ts, dir, size);
        return trigger.multiplier(zeroForOne, -1e18, 1, o);
    }

    // ================================================================== truth table

    /// @dev direction × side × age × size, explicit columns. "Against" = up-move & sell, or down-move & buy.
    function test_truthTable_directionAgeSize() public view {
        int256[7] memory dirs = [int256(1), -1, 0, 2, -2, type(int256).max, type(int256).min];
        bool[7] memory againstSell = [true, false, false, false, false, false, false]; // zeroForOne == true
        bool[7] memory againstBuy = [false, true, false, false, false, false, false]; // zeroForOne == false
        uint256 rows;
        for (uint256 d; d < dirs.length; ++d) {
            rows += _checkAgesAndSizes(dirs[d], true, againstSell[d]);
            rows += _checkAgesAndSizes(dirs[d], false, againstBuy[d]);
        }
        assertEq(rows, 7 * 2 * 8 * 5);
    }

    function _checkAgesAndSizes(int256 dir, bool zeroForOne, bool against) internal view returns (uint256 rows) {
        // labels: never, future, age 0, age 1, age W-1, age W, age W+1, very old
        uint256[8] memory ts = [uint256(0), NOW + 2, NOW, NOW - 1, NOW - (W - 1), NOW - W, NOW - (W + 1), 1];
        bool[8] memory ageOk = [false, true, true, true, true, true, false, false];
        uint256[5] memory sizes = [uint256(0), MOVE - 1, MOVE, MOVE + 1, type(uint256).max];
        bool[5] memory sizeOk = [false, false, false, true, true];
        for (uint256 a; a < ts.length; ++a) {
            for (uint256 s; s < sizes.length; ++s) {
                uint256 expected = (against && ageOk[a] && sizeOk[s]) ? DISC : WAD;
                assertEq(
                    _m(zeroForOne, ts[a], dir, sizes[s]),
                    expected,
                    string.concat("dir=", vm.toString(dir), " a=", vm.toString(a), " s=", vm.toString(s))
                );
                ++rows;
            }
        }
    }

    function test_upMove_ethSell_discounted_ethBuy_base() public view {
        assertEq(_m(true, NOW - 3, 1, 6), DISC);
        assertEq(_m(false, NOW - 3, 1, 6), WAD);
    }

    function test_downMove_ethBuy_discounted_ethSell_base() public view {
        assertEq(_m(false, NOW - 3, -1, 6), DISC);
        assertEq(_m(true, NOW - 3, -1, 6), WAD);
    }

    // ================================================================== off by default

    function test_offByDefault() public {
        CounterMoveDiscount fresh = new CounterMoveDiscount(admin);
        assertFalse(fresh.enabled());
        assertEq(fresh.discountWad(), WAD);
        assertEq(fresh.window(), 12);
        assertEq(fresh.moveBps(), 5);
        OracleState memory o;
        o.lastMove = LastMove(NOW - 1, 1, 100);
        assertEq(fresh.multiplier(true, 0, 1, o), WAD, "disabled: 1x on a qualifying against-move swap");
    }

    function test_disabled_alwaysBase() public {
        vm.prank(admin);
        trigger.setEnabled(false);
        assertEq(_m(true, NOW - 3, 1, 6), WAD);
        assertEq(_m(false, NOW - 3, -1, 6), WAD);
    }

    function test_enabledWithDefaultDiscount_isOneX() public {
        CounterMoveDiscount fresh = new CounterMoveDiscount(admin);
        vm.prank(admin);
        fresh.setEnabled(true);
        OracleState memory o;
        o.lastMove = LastMove(NOW - 1, 1, 100);
        assertEq(fresh.multiplier(true, 0, 1, o), WAD);
    }

    function test_neverAboveOneX_andIgnoresAmountPriceSqrt() public view {
        OracleState memory o;
        o.price = 0;
        o.sqrtPriceX96 = 0;
        o.lastMove = LastMove(NOW - 1, 1, 6);
        assertEq(trigger.multiplier(true, type(int256).min, 0, o), DISC);
        assertEq(trigger.multiplier(true, type(int256).max, type(uint160).max, o), DISC);
    }

    // ================================================================== constructor and setters

    function test_constructor_emitsDefaults() public {
        vm.expectEmit();
        emit CounterMoveDiscount.WindowSet(12);
        vm.expectEmit();
        emit CounterMoveDiscount.MoveBpsSet(5);
        vm.expectEmit();
        emit CounterMoveDiscount.DiscountSet(WAD);
        vm.expectEmit();
        emit CounterMoveDiscount.EnabledSet(false);
        new CounterMoveDiscount(admin);
    }

    function test_constructor_rejectsZeroAdmin() public {
        vm.expectRevert(CounterMoveDiscount.CounterMoveDiscount__ZeroAdmin.selector);
        new CounterMoveDiscount(address(0));
    }

    function test_bounds_constants() public view {
        assertEq(trigger.MIN_DISCOUNT_WAD(), 0.8e18);
        assertEq(trigger.MAX_DISCOUNT_WAD(), 1e18);
        assertEq(trigger.MIN_MOVE_BPS(), 1);
        assertEq(trigger.MAX_MOVE_BPS(), 50);
        for (uint256 w; w <= 20; ++w) {
            assertEq(trigger.isAllowedWindow(w), w == 1 || w == 2 || w == 5 || w == 12);
        }
    }

    function test_setters_onlyAdmin() public {
        address eve = makeAddr("eve");
        bytes memory err = abi.encodeWithSelector(
            IAccessControl.AccessControlUnauthorizedAccount.selector, eve, trigger.DEFAULT_ADMIN_ROLE()
        );
        vm.startPrank(eve);
        vm.expectRevert(err);
        trigger.setEnabled(false);
        vm.expectRevert(err);
        trigger.setWindow(5);
        vm.expectRevert(err);
        trigger.setMoveBps(6);
        vm.expectRevert(err);
        trigger.setDiscount(0.95e18);
        vm.stopPrank();
    }

    function test_setters_emitStoreAndBounds() public {
        vm.startPrank(admin);
        vm.expectEmit(address(trigger));
        emit CounterMoveDiscount.EnabledSet(false);
        trigger.setEnabled(false);
        assertFalse(trigger.enabled());

        vm.expectEmit(address(trigger));
        emit CounterMoveDiscount.WindowSet(2);
        trigger.setWindow(2);
        assertEq(trigger.window(), 2);
        vm.expectRevert(abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidWindow.selector, 3));
        trigger.setWindow(3);

        vm.expectEmit(address(trigger));
        emit CounterMoveDiscount.MoveBpsSet(50);
        trigger.setMoveBps(50);
        assertEq(trigger.moveBps(), 50);
        vm.expectRevert(abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidMoveBps.selector, 0));
        trigger.setMoveBps(0);
        vm.expectRevert(abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidMoveBps.selector, 51));
        trigger.setMoveBps(51);

        vm.expectEmit(address(trigger));
        emit CounterMoveDiscount.DiscountSet(0.8e18);
        trigger.setDiscount(0.8e18);
        assertEq(trigger.discountWad(), 0.8e18);
        vm.expectRevert(
            abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidDiscount.selector, 0.8e18 - 1)
        );
        trigger.setDiscount(0.8e18 - 1);
        vm.expectRevert(
            abi.encodeWithSelector(CounterMoveDiscount.CounterMoveDiscount__InvalidDiscount.selector, 1e18 + 1)
        );
        trigger.setDiscount(1e18 + 1);
        vm.stopPrank();
    }

    function test_supportsInterface() public view {
        assertTrue(trigger.supportsInterface(type(IAccessControl).interfaceId));
    }
}
