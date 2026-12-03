// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {LastMove, OracleState, TRIGGER_RETURN_LENGTH, WAD} from "../../src/interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";
import {TriggerRules} from "../../src/libraries/TriggerRules.sol";

contract CompositeCaller {
    function call(address target, bytes memory data) external view returns (bool ok, bytes memory ret) {
        return SafeCall.staticcallExact(target, 30_000, data, TRIGGER_RETURN_LENGTH);
    }
}

contract CompositeTriggerTest is Test {
    uint256 internal constant NOW = 1_800_000_000;
    uint256 internal constant FEE = 3000;
    uint160 internal constant SQRT = 4_124_225_011_839_960_000_000_000; // ≈ 2,709.6 USDC/ETH
    uint256 internal constant TW_K = 1.5e18;
    uint256 internal constant GAP_K = 1.8e18;
    uint256 internal constant DISC = 0.9e18;

    address internal admin = makeAddr("timelock");
    CompositeTrigger internal trigger;
    uint256 internal pool;

    // Scenarios: which rule's condition holds for the swap.
    uint256 internal constant N = 0; // nothing
    uint256 internal constant WM = 1; // with a qualifying move (TW condition)
    uint256 internal constant G = 2; // gap exceeds δ
    uint256 internal constant WG = 3; // with move and gap
    uint256 internal constant A = 4; // against a qualifying move (CM condition)
    uint256 internal constant AG = 5; // against move and gap

    // Expected result codes.
    uint8 internal constant ONE = 0;
    uint8 internal constant TWK = 1;
    uint8 internal constant GK = 2;
    uint8 internal constant DS = 3;

    function setUp() public {
        vm.warp(NOW);
        trigger = new CompositeTrigger(admin, FEE, 0);
        pool = TriggerRules.poolPrice(SQRT);
    }

    function _configure(bool tw, bool gap, bool cm) internal {
        vm.startPrank(admin);
        trigger.setTimeWindowRule(tw, 12, 5, TW_K);
        trigger.setGapRule(gap, 0, GAP_K);
        trigger.setCounterMoveRule(cm, 12, 5, DISC);
        vm.stopPrank();
    }

    /// @dev The swap is always an ETH buy (zeroForOne == false). Up-move = with; down-move = against.
    ///      Gap: P_ref 1 % above the pool (d ≈ 99 bps > fee 30 bps); no gap: P_ref == pool (d = 0).
    function _m(uint256 scenario) internal view returns (uint256) {
        OracleState memory o;
        bool gap = scenario == G || scenario == WG || scenario == AG;
        o.price = gap ? pool * 101 / 100 : pool;
        o.timestamp = NOW;
        if (scenario == WM || scenario == WG) o.lastMove = LastMove(NOW - 3, 1, 6);
        if (scenario == A || scenario == AG) o.lastMove = LastMove(NOW - 3, -1, 6);
        return trigger.multiplier(false, -1e18, SQRT, o);
    }

    function _value(uint8 code) internal pure returns (uint256) {
        if (code == TWK) return TW_K;
        if (code == GK) return GAP_K;
        if (code == DS) return DISC;
        return WAD;
    }

    // ================================================================== truth table (owner combination rule)

    /// @dev Enabled set (TW, Gap, CM) × scenario, explicit expectations. Surcharge beats discount; max of k's (here
    ///      GAP_K > TW_K); a surcharged swap is never discounted.
    function test_truthTable_enabledRulesByScenario() public {
        // columns: N, WM, G, WG, A, AG
        uint8[6][8] memory want = [
            [ONE, ONE, ONE, ONE, ONE, ONE], // none
            [ONE, TWK, ONE, TWK, ONE, ONE], // TW
            [ONE, ONE, GK, GK, ONE, GK], // Gap
            [ONE, TWK, GK, GK, ONE, GK], // TW + Gap
            [ONE, ONE, ONE, ONE, DS, DS], // CM
            [ONE, TWK, ONE, TWK, DS, DS], // TW + CM
            [ONE, ONE, GK, GK, DS, GK], // Gap + CM
            [ONE, TWK, GK, GK, DS, GK] // all
        ];
        uint256 rows;
        for (uint256 set; set < 8; ++set) {
            _configure(set & 1 != 0, set & 2 != 0, set & 4 != 0);
            for (uint256 s; s < 6; ++s) {
                assertEq(_m(s), _value(want[set][s]), string.concat("set ", vm.toString(set), " s ", vm.toString(s)));
                ++rows;
            }
        }
        assertEq(rows, 48);
    }

    function test_maxK_whenTimeWindowKIsLarger() public {
        vm.startPrank(admin);
        trigger.setTimeWindowRule(true, 12, 5, 2e18);
        trigger.setGapRule(true, 0, 1.2e18);
        vm.stopPrank();
        assertEq(_m(WG), 2e18);
        assertEq(_m(G), 1.2e18);
    }

    function test_surchargeWithKOfOne_stillBlocksDiscount() public {
        // A surcharge rule with k = 1x fires: the swap is "surcharged" at 1x and is not discounted.
        vm.startPrank(admin);
        trigger.setTimeWindowRule(false, 12, 5, 2e18);
        trigger.setGapRule(true, 0, WAD);
        trigger.setCounterMoveRule(true, 12, 5, DISC);
        vm.stopPrank();
        assertEq(_m(AG), WAD);
        assertEq(_m(A), DISC);
    }

    function test_sellSide_mirrors() public {
        _configure(true, true, true);
        OracleState memory o;
        o.price = pool; // no gap
        o.lastMove = LastMove(NOW - 3, -1, 6); // down-move: with sells, against buys
        assertEq(trigger.multiplier(true, 0, SQRT, o), TW_K);
        assertEq(trigger.multiplier(false, 0, SQRT, o), DISC);
        o.price = pool * 99 / 100; // pool above the reference: a sell gains → gap fires for sells
        o.lastMove = LastMove(0, 0, 0);
        assertEq(trigger.multiplier(true, 0, SQRT, o), GAP_K);
        assertEq(trigger.multiplier(false, 0, SQRT, o), WAD);
    }

    // ================================================================== rules that can't evaluate don't fire

    function test_invalidPrice_gapDoesNotFire_otherRulesStillApply() public {
        _configure(true, true, true);
        OracleState memory o;
        o.lastMove = LastMove(NOW - 3, -1, 6); // against an ETH buy
        o.price = 0;
        assertEq(trigger.multiplier(false, 0, SQRT, o), DISC, "price 0: gap silent, discount applies");
        o.price = type(uint256).max;
        assertEq(trigger.multiplier(false, 0, SQRT, o), DISC, "price over max");
        o.price = pool * 101 / 100;
        assertEq(trigger.multiplier(false, 0, 0, o), DISC, "sqrtPrice 0");
    }

    function test_badLastMove_noSurchargeNoDiscount() public {
        _configure(true, true, true);
        OracleState memory o;
        o.price = pool;
        int256[4] memory bad = [int256(0), 2, -2, type(int256).min];
        for (uint256 i; i < bad.length; ++i) {
            o.lastMove = LastMove(NOW - 1, bad[i], 100);
            assertEq(trigger.multiplier(false, 0, SQRT, o), WAD, "bad direction");
            assertEq(trigger.multiplier(true, 0, SQRT, o), WAD, "bad direction sell");
        }
        o.lastMove = LastMove(0, 1, 100); // timestamp 0
        assertEq(trigger.multiplier(false, 0, SQRT, o), WAD);
        assertEq(trigger.multiplier(true, 0, SQRT, o), WAD);
        // bad move, but the gap still fires
        o.lastMove = LastMove(NOW - 1, 7, 100);
        o.price = pool * 101 / 100;
        assertEq(trigger.multiplier(false, 0, SQRT, o), GAP_K);
    }

    function test_extremeInputs_doNotRevert() public {
        _configure(true, true, true);
        OracleState memory o;
        o.price = type(uint128).max;
        o.lastMove = LastMove(type(uint256).max, 1, type(uint256).max);
        trigger.multiplier(true, type(int256).min, type(uint160).max, o);
        trigger.multiplier(false, type(int256).max, 1, o);
        o.price = 1;
        trigger.multiplier(true, 0, type(uint160).max, o);
    }

    function test_safeCall_returns32Bytes() public {
        CompositeCaller caller = new CompositeCaller();
        OracleState memory o;
        o.price = pool;
        o.lastMove = LastMove(NOW - 1, 1, 6);
        (bool ok, bytes memory ret) =
            caller.call(address(trigger), abi.encodeCall(IToxicityTrigger.multiplier, (false, int256(0), SQRT, o)));
        assertTrue(ok);
        assertEq(ret.length, TRIGGER_RETURN_LENGTH);
        assertEq(abi.decode(ret, (uint256)), 2e18); // default TW k
    }

    // ================================================================== defaults, constructor, setters

    function test_defaults() public view {
        (bool on, uint256 w, uint256 mb, uint256 k) = trigger.timeWindowRule();
        assertTrue(on);
        assertEq(w, 12);
        assertEq(mb, 5);
        assertEq(k, 2e18);
        int256 d;
        (on, d, k) = trigger.gapRule();
        assertFalse(on);
        assertEq(d, 0);
        assertEq(k, 2e18);
        (on, w, mb, k) = trigger.counterMoveRule();
        assertFalse(on);
        assertEq(w, 12);
        assertEq(mb, 5);
        assertEq(k, WAD);
        assertEq(trigger.baseFeePips(), FEE);
    }

    /// @dev Default config behaves exactly like the default TimeWindowTrigger: with move → 2x, gap/against → 1x.
    function test_defaults_onlyTimeWindowActive() public view {
        assertEq(_m(WM), 2e18);
        assertEq(_m(G), WAD);
        assertEq(_m(A), WAD);
        assertEq(_m(AG), WAD);
    }

    function test_maxLpFee_matchesV4() public view {
        assertEq(trigger.MAX_LP_FEE(), LPFeeLibrary.MAX_LP_FEE);
    }

    function test_constructor_requiresDeltaAndChecks() public {
        CompositeTrigger t = new CompositeTrigger(admin, 500, -1_000);
        (, int256 d,) = t.gapRule();
        assertEq(d, -1_000);
        vm.expectRevert(CompositeTrigger.CompositeTrigger__ZeroAdmin.selector);
        new CompositeTrigger(address(0), FEE, 0);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidBaseFee.selector, 0));
        new CompositeTrigger(admin, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidBaseFee.selector, 1_000_001));
        new CompositeTrigger(admin, 1_000_001, 0);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDelta.selector, int256(2_001)));
        new CompositeTrigger(admin, FEE, 2_001);
        vm.expectRevert(
            abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDelta.selector, int256(-1_001))
        );
        new CompositeTrigger(admin, FEE, -1_001);
        new CompositeTrigger(admin, 1_000_000, 2_000);
    }

    function test_constructor_emitsRuleEvents() public {
        vm.expectEmit();
        emit CompositeTrigger.TimeWindowRuleSet(true, 12, 5, 2e18);
        vm.expectEmit();
        emit CompositeTrigger.GapRuleSet(false, 150, 2e18);
        vm.expectEmit();
        emit CompositeTrigger.CounterMoveRuleSet(false, 12, 5, WAD);
        new CompositeTrigger(admin, FEE, 150);
    }

    function test_setters_onlyAdmin() public {
        address eve = makeAddr("eve");
        bytes memory err = abi.encodeWithSelector(
            IAccessControl.AccessControlUnauthorizedAccount.selector, eve, trigger.DEFAULT_ADMIN_ROLE()
        );
        vm.startPrank(eve);
        vm.expectRevert(err);
        trigger.setTimeWindowRule(false, 12, 5, 2e18);
        vm.expectRevert(err);
        trigger.setGapRule(true, 0, 2e18);
        vm.expectRevert(err);
        trigger.setCounterMoveRule(true, 12, 5, DISC);
        vm.stopPrank();
    }

    function test_setters_storeEmitAndToggleIndependently() public {
        vm.startPrank(admin);
        vm.expectEmit(address(trigger));
        emit CompositeTrigger.GapRuleSet(true, -500, 1.1e18);
        trigger.setGapRule(true, -500, 1.1e18);
        vm.expectEmit(address(trigger));
        emit CompositeTrigger.CounterMoveRuleSet(true, 2, 50, 0.8e18);
        trigger.setCounterMoveRule(true, 2, 50, 0.8e18);
        vm.expectEmit(address(trigger));
        emit CompositeTrigger.TimeWindowRuleSet(false, 1, 1, 1e18);
        trigger.setTimeWindowRule(false, 1, 1, 1e18);
        vm.stopPrank();

        (bool on, uint256 w, uint256 mb, uint256 k) = trigger.timeWindowRule();
        assertFalse(on);
        assertEq(w, 1);
        assertEq(mb, 1);
        assertEq(k, 1e18);
        int256 d;
        (on, d, k) = trigger.gapRule();
        assertTrue(on);
        assertEq(d, -500);
        assertEq(k, 1.1e18);
        (on, w, mb, k) = trigger.counterMoveRule();
        assertTrue(on);
        assertEq(w, 2);
        assertEq(mb, 50);
        assertEq(k, 0.8e18);

        // Turning one rule off leaves the others on.
        vm.prank(admin);
        trigger.setGapRule(false, -500, 1.1e18);
        (on,,,) = trigger.counterMoveRule();
        assertTrue(on);
        (on,,) = trigger.gapRule();
        assertFalse(on);
    }

    function test_setters_rejectOutOfBounds() public {
        vm.startPrank(admin);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidWindow.selector, 3));
        trigger.setTimeWindowRule(true, 3, 5, 2e18);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMoveBps.selector, 51));
        trigger.setTimeWindowRule(true, 12, 51, 2e18);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMoveBps.selector, 0));
        trigger.setCounterMoveRule(true, 12, 0, DISC);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMultiplier.selector, 2e18 + 1));
        trigger.setTimeWindowRule(true, 12, 5, 2e18 + 1);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidMultiplier.selector, WAD - 1));
        trigger.setGapRule(true, 0, WAD - 1);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDelta.selector, int256(2_001)));
        trigger.setGapRule(true, 2_001, 2e18);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDiscount.selector, 0.8e18 - 1));
        trigger.setCounterMoveRule(true, 12, 5, 0.8e18 - 1);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidDiscount.selector, 1e18 + 1));
        trigger.setCounterMoveRule(true, 12, 5, 1e18 + 1);
        vm.expectRevert(abi.encodeWithSelector(CompositeTrigger.CompositeTrigger__InvalidWindow.selector, 0));
        trigger.setCounterMoveRule(true, 0, 5, DISC);
        vm.stopPrank();
    }

    function test_allowedWindows() public view {
        for (uint256 w; w <= 20; ++w) {
            assertEq(trigger.isAllowedWindow(w), w == 1 || w == 2 || w == 5 || w == 12);
        }
    }

    function test_supportsInterface() public view {
        assertTrue(trigger.supportsInterface(type(IAccessControl).interfaceId));
    }
}
