// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {GapTrigger} from "../../src/GapTrigger.sol";
import {LastMove, OracleState, TRIGGER_RETURN_LENGTH, WAD} from "../../src/interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";

/// @dev Calls the trigger the way the hook will (SafeCall, exact 32-byte return).
contract GapTriggerCaller {
    function call(address target, bytes memory data) external view returns (bool ok, bytes memory ret) {
        return SafeCall.staticcallExact(target, 30_000, data, TRIGGER_RETURN_LENGTH);
    }
}

contract GapTriggerTest is Test {
    uint256 internal constant FEE = 3000;
    uint256 internal constant K = 2e18;
    // ≈ 2,709 USDC/ETH in pool orientation (a Base 0.30 % pool value).
    uint160 internal constant SQRT = 4_124_225_011_839_960_000_000_000;

    address internal admin = makeAddr("timelock");
    GapTrigger internal trigger;
    uint256 internal pool; // poolPrice(SQRT), 1e18

    function setUp() public {
        trigger = new GapTrigger(admin, FEE, 0, K);
        pool = trigger.poolPrice(SQRT);
    }

    function _oracle(uint256 price) internal pure returns (OracleState memory o) {
        o.price = price;
        o.sqrtPriceX96 = 1; // unused by the trigger
        o.timestamp = 1;
        o.lastMove = LastMove(0, 0, 0);
    }

    function _m(bool zeroForOne, uint160 sqrtP, uint256 price) internal view returns (uint256) {
        return trigger.multiplier(zeroForOne, -1e18, sqrtP, _oracle(price));
    }

    /// @dev Reference price whose buy-side deviation d = (ref − pool) / ref is `dPips` (floored).
    function _refForBuyDeviation(int256 dPips) internal view returns (uint256) {
        return pool * 1e6 / uint256(1e6 - dPips);
    }

    // ================================================================== truth table

    /// @dev side × deviation × δ, explicit expectations. A buy-side deviation dv makes the sell-side deviation −dv
    ///      (same denominator P_ref). Fee 3000 pips, so the thresholds fee + δ are 2000, 3000 and 5000 pips; the
    ///      deviations stay ≥ 1000 pips away from every threshold.
    function test_truthTable_sideDeviationDelta() public {
        int256[5] memory dv = [int256(-10_000), -4_000, 0, 4_000, 10_000];
        int256[3] memory deltas = [int256(-1_000), 0, 2_000];
        // expected[delta][dv] for an ETH buy (zeroForOne == false): dv − 3000 > δ
        bool[5][3] memory buy = [
            [false, false, false, true, true], // δ = −1000: dv > 2000
            [false, false, false, true, true], // δ = 0:     dv > 3000
            [false, false, false, false, true] // δ = 2000:  dv > 5000
        ];
        // expected for an ETH sell (zeroForOne == true): −dv − 3000 > δ
        bool[5][3] memory sell =
            [[true, true, false, false, false], [true, true, false, false, false], [true, false, false, false, false]];
        uint256 rows;
        for (uint256 j; j < 3; ++j) {
            vm.prank(admin);
            trigger.setDelta(deltas[j]);
            for (uint256 i; i < 5; ++i) {
                uint256 ref = _refForBuyDeviation(dv[i]);
                assertEq(_m(false, SQRT, ref), buy[j][i] ? K : WAD, string.concat("buy dv=", vm.toString(dv[i])));
                assertEq(_m(true, SQRT, ref), sell[j][i] ? K : WAD, string.concat("sell dv=", vm.toString(dv[i])));
                rows += 2;
            }
        }
        assertEq(rows, 30);
    }

    // ================================================================== exact boundary (x == δ is not a surcharge)

    function _checkBuyBoundary(int256 delta) internal {
        vm.prank(admin);
        trigger.setDelta(delta);
        uint256 t = uint256(int256(FEE) + delta);
        // Buy flags iff ref·(1e6 − T) > pool·1e6. r0 = ⌊pool·1e6 / (1e6 − T)⌋ is the largest unflagged ref.
        uint256 r0 = pool * 1e6 / (1e6 - t);
        assertEq(_m(false, SQRT, r0), WAD, "buy at boundary");
        assertEq(_m(false, SQRT, r0 + 1), K, "buy one wei past boundary");
    }

    function _checkSellBoundary(int256 delta) internal {
        vm.prank(admin);
        trigger.setDelta(delta);
        uint256 t = uint256(int256(FEE) + delta);
        // Sell flags iff pool·1e6 > ref·(1e6 + T). r1 = ⌈pool·1e6 / (1e6 + T)⌉ is the smallest unflagged ref.
        uint256 r1 = (pool * 1e6 + (1e6 + t) - 1) / (1e6 + t);
        assertEq(_m(true, SQRT, r1), WAD, "sell at boundary");
        assertEq(_m(true, SQRT, r1 - 1), K, "sell one wei past boundary");
    }

    function test_boundary_buy_strict() public {
        _checkBuyBoundary(-1_000);
        _checkBuyBoundary(0);
        _checkBuyBoundary(2_000);
    }

    function test_boundary_sell_strict() public {
        _checkSellBoundary(-1_000);
        _checkSellBoundary(0);
        _checkSellBoundary(2_000);
    }

    /// @dev x == δ exactly is not a surcharge. With fee 1000 and δ = −1000 the threshold fee + δ is 0, so x == δ
    ///      means pool == ref (d = 0): no surcharge on either side; one wei either way flags the matching side.
    function test_boundary_equalityIsNotFlagged() public {
        GapTrigger t = new GapTrigger(admin, 1_000, -1_000, K);
        uint160 s = uint160(1 << 96);
        uint256 p = t.poolPrice(s);
        assertEq(p, 1e30);
        assertEq(t.multiplier(false, 0, s, _oracle(p)), WAD, "buy, x == delta");
        assertEq(t.multiplier(true, 0, s, _oracle(p)), WAD, "sell, x == delta");
        assertEq(t.multiplier(false, 0, s, _oracle(p + 1)), K, "buy, x > delta");
        assertEq(t.multiplier(true, 0, s, _oracle(p - 1)), K, "sell, x > delta");
    }

    // ================================================================== fail-open inputs

    function test_invalidInputs_returnBase() public view {
        uint256 maxP = trigger.MAX_PRICE();
        assertEq(_m(false, 0, 3_000e18), WAD, "sqrt 0");
        assertEq(_m(true, 0, 3_000e18), WAD, "sqrt 0 sell");
        assertEq(_m(false, SQRT, 0), WAD, "price 0");
        assertEq(_m(false, SQRT, maxP + 1), WAD, "price over max");
        assertEq(_m(true, SQRT, type(uint256).max), WAD, "price max uint");
    }

    function test_extremeInputs_doNotRevert() public view {
        uint256 maxP = trigger.MAX_PRICE();
        // Pool far above a tiny reference: a sell is flagged, a buy is not.
        assertEq(_m(true, type(uint160).max, 1), K);
        assertEq(_m(false, type(uint160).max, 1), WAD);
        // Pool ≈ 0 against the largest valid reference: a buy is flagged, a sell is not.
        assertEq(_m(false, 1, maxP), K);
        assertEq(_m(true, 1, maxP), WAD);
        assertEq(_m(true, type(uint160).max, maxP), K);
    }

    function test_ignoresAmountAndOracleFieldsOtherThanPrice() public view {
        uint256 ref = _refForBuyDeviation(10_000);
        OracleState memory o = _oracle(ref);
        o.sqrtPriceX96 = type(uint256).max;
        o.timestamp = 0;
        o.lastMove = LastMove(type(uint256).max, -1, type(uint256).max);
        assertEq(trigger.multiplier(false, type(int256).min, SQRT, o), K);
        assertEq(trigger.multiplier(false, type(int256).max, SQRT, o), K);
    }

    function test_poolPrice_knownValues() public view {
        assertEq(trigger.poolPrice(uint160(1 << 96)), 1e30); // raw price 1 → 1e12 USDC per ETH
        assertEq(trigger.poolPrice(0), 0);
        trigger.poolPrice(type(uint160).max); // no revert
        // ≈ 2,709.6 USDC/ETH
        assertApproxEqRel(pool, 2_709.6e18, 0.001e18);
    }

    function test_safeCall_returns32Bytes_andDecodes() public {
        GapTriggerCaller caller = new GapTriggerCaller();
        bytes memory data = abi.encodeCall(
            IToxicityTrigger.multiplier, (false, int256(-1e18), SQRT, _oracle(_refForBuyDeviation(10_000)))
        );
        (bool ok, bytes memory ret) = caller.call(address(trigger), data);
        assertTrue(ok);
        assertEq(ret.length, TRIGGER_RETURN_LENGTH);
        assertEq(abi.decode(ret, (uint256)), K);
    }

    function test_kAppliesAndKOfOneNeverSurcharges() public {
        uint256 ref = _refForBuyDeviation(10_000);
        vm.prank(admin);
        trigger.setMultiplier(1.5e18);
        assertEq(_m(false, SQRT, ref), 1.5e18);
        vm.prank(admin);
        trigger.setMultiplier(WAD);
        assertEq(_m(false, SQRT, ref), WAD);
    }

    // ================================================================== constructor and setters

    function test_constructor_storesParams() public {
        GapTrigger t = new GapTrigger(admin, 500, -250, 1.25e18);
        assertEq(t.baseFeePips(), 500);
        assertEq(t.deltaPips(), -250);
        assertEq(t.kWad(), 1.25e18);
        assertTrue(t.hasRole(t.DEFAULT_ADMIN_ROLE(), admin));
        assertEq(t.MIN_DELTA_PIPS(), -1_000);
        assertEq(t.MAX_DELTA_PIPS(), 2_000);
        assertEq(t.MAX_PRICE(), type(uint128).max);
    }

    function test_constructor_emitsEvents() public {
        vm.expectEmit();
        emit GapTrigger.DeltaSet(-1_000);
        vm.expectEmit();
        emit GapTrigger.MultiplierSet(2e18);
        new GapTrigger(admin, FEE, -1_000, 2e18);
    }

    function test_constructor_rejects() public {
        vm.expectRevert(GapTrigger.GapTrigger__ZeroAdmin.selector);
        new GapTrigger(address(0), FEE, 0, K);
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidBaseFee.selector, 0));
        new GapTrigger(admin, 0, 0, K);
        uint256 over = uint256(LPFeeLibrary.MAX_LP_FEE) + 1;
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidBaseFee.selector, over));
        new GapTrigger(admin, over, 0, K);
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidDelta.selector, int256(2_001)));
        new GapTrigger(admin, FEE, 2_001, K);
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidMultiplier.selector, WAD - 1));
        new GapTrigger(admin, FEE, 0, WAD - 1);
    }

    function test_maxLpFee_matchesV4() public view {
        assertEq(trigger.MAX_LP_FEE(), LPFeeLibrary.MAX_LP_FEE);
    }

    function test_constructor_acceptsMaxLpFee() public {
        GapTrigger t = new GapTrigger(admin, LPFeeLibrary.MAX_LP_FEE, 0, K);
        assertEq(t.baseFeePips(), LPFeeLibrary.MAX_LP_FEE);
    }

    function test_setters_onlyAdmin() public {
        address eve = makeAddr("eve");
        bytes memory err = abi.encodeWithSelector(
            IAccessControl.AccessControlUnauthorizedAccount.selector, eve, trigger.DEFAULT_ADMIN_ROLE()
        );
        vm.startPrank(eve);
        vm.expectRevert(err);
        trigger.setDelta(100);
        vm.expectRevert(err);
        trigger.setMultiplier(1.5e18);
        vm.stopPrank();
    }

    function test_setters_emitStoreAndBounds() public {
        int256 minD = trigger.MIN_DELTA_PIPS();
        int256 maxD = trigger.MAX_DELTA_PIPS();
        vm.startPrank(admin);
        vm.expectEmit(address(trigger));
        emit GapTrigger.DeltaSet(minD);
        trigger.setDelta(minD);
        assertEq(trigger.deltaPips(), minD);
        trigger.setDelta(maxD);
        assertEq(trigger.deltaPips(), maxD);
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidDelta.selector, minD - 1));
        trigger.setDelta(minD - 1);
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidDelta.selector, maxD + 1));
        trigger.setDelta(maxD + 1);

        vm.expectEmit(address(trigger));
        emit GapTrigger.MultiplierSet(WAD);
        trigger.setMultiplier(WAD);
        assertEq(trigger.kWad(), WAD);
        trigger.setMultiplier(2e18);
        assertEq(trigger.kWad(), 2e18);
        vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidMultiplier.selector, 2e18 + 1));
        trigger.setMultiplier(2e18 + 1);
        vm.stopPrank();
    }

    function test_supportsInterface() public view {
        assertTrue(trigger.supportsInterface(type(IAccessControl).interfaceId));
    }
}
