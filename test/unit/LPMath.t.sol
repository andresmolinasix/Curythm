// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test, stdError} from "forge-std/Test.sol";

import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {LPMath} from "../../src/libraries/LPMath.sol";

/// @notice C1 unit tests: range edges, revert paths, raw layer vs v4 SqrtPriceMath and vs the WAD layer.
contract LPMathTest is Test {
    uint256 internal constant L = 1000e18;
    uint256 internal constant PA = 2500e18;
    uint256 internal constant PB = 3500e18;

    // ETH/USDC (18/6) ticks: P_human = 1.0001^tick · 1e12, so ~3000 USDC/ETH is near tick -195,000.
    int24 internal constant TL = -198_060; // ≈ 2500 USDC/ETH
    int24 internal constant TU = -194_700; // ≈ 3500 USDC/ETH
    uint128 internal constant LRAW = 1e15; // L_human = 1000

    // ------------------------------------------------------------------------------------- human / WAD layer

    function test_amounts_belowRange_allEth() public pure {
        (uint256 x, uint256 y) = LPMath.amounts(L, 2000e18, PA, PB);
        assertEq(y, 0);
        assertEq(x, LPMath.xMax(L, PA, PB));
        assertEq(LPMath.gamma(L, 2000e18, PA, PB), 0);
        assertEq(LPMath.cashGamma(L, 2000e18, PA, PB), 0);
    }

    function test_amounts_aboveRange_allUsdc() public pure {
        (uint256 x, uint256 y) = LPMath.amounts(L, 4000e18, PA, PB);
        assertEq(x, 0);
        // L·(√Pb − √Pa) = 1000·(59.1608 − 50) ≈ 9160.8
        assertApproxEqRel(y, 9160.797831e18, 1e12);
        assertEq(LPMath.delta(L, 4000e18, PA, PB), 0);
        assertEq(LPMath.value(L, 4000e18, PA, PB), y);
    }

    function test_amounts_atLowerBound_allEth_gammaZero() public pure {
        (uint256 x, uint256 y) = LPMath.amounts(L, PA, PA, PB);
        assertEq(x, LPMath.xMax(L, PA, PB));
        assertEq(y, 0);
        assertEq(LPMath.gamma(L, PA, PA, PB), 0, "gamma is 0 at Pa (strict range)");
    }

    function test_amounts_atUpperBound_allUsdc_gammaZero() public pure {
        (uint256 x,) = LPMath.amounts(L, PB, PA, PB);
        assertEq(x, 0);
        assertEq(LPMath.cashGamma(L, PB, PA, PB), 0);
    }

    function test_gammaUnbounded_and_cashGamma_relation() public pure {
        int256 g = LPMath.gammaUnbounded(L, 3000e18);
        int256 cg = LPMath.cashGammaUnbounded(L, 3000e18);
        // cash gamma = Γ·P²
        assertApproxEqRel(cg, g * 3000 * 3000, 1e9);
    }

    function test_lActive_halfOpen() public pure {
        LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](2);
        ps[0] = LPMath.RangeWad(100e18, 2000e18, 3000e18);
        ps[1] = LPMath.RangeWad(50e18, 3000e18, 4000e18);
        assertEq(LPMath.lActive(ps, 3000e18), 50e18, "Pb excluded, Pa included");
        assertEq(LPMath.lActive(ps, 2000e18), 100e18);
        assertEq(LPMath.lActive(ps, 4000e18), 0);
        assertEq(LPMath.gammaBook(ps, 4000e18), 0);
    }

    function test_stripBucketWeights_edgeCases() public pure {
        LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](1);
        ps[0] = LPMath.RangeWad(L, PA, PB);
        assertEq(LPMath.stripBucketWeights(ps, new uint256[](1)).length, 0, "fewer than 2 edges");

        uint256[] memory edges = new uint256[](3);
        (edges[0], edges[1], edges[2]) = (3000e18, 2000e18, 5000e18); // first bucket non-increasing
        uint256[] memory w = LPMath.stripBucketWeights(ps, edges);
        assertEq(w[0], 0);
        // Second bucket [2000, 5000] covers the whole range: Δ-like, so rounded up, xMax is an amount, rounded down.
        assertEq(w[1], LPMath.delta(L, 2000e18, PA, PB));
        assertGe(w[1], LPMath.xMax(L, PA, PB));
        assertLe(w[1], LPMath.xMax(L, PA, PB) + 2);
    }

    function test_liquidityFromValue_valueRoundTrip() public pure {
        uint256 l = LPMath.liquidityFromValue(10_000e18, 3000e18, PA, PB);
        assertApproxEqRel(LPMath.value(l, 3000e18, PA, PB), 10_000e18, 1e6);
    }

    // ------------------------------------------------------------------------------------------------ sqrtWad

    /// @dev Expected values: ⌊√(x · 1e18)⌋ from Python `Decimal` at 80 digits.
    function test_sqrtWad_knownValues() public pure {
        assertEq(LPMath.sqrtWad(0), 0);
        assertEq(LPMath.sqrtWad(1), 1e9, "1 wei -> 1e-9");
        assertEq(LPMath.sqrtWad(1e18), 1e18);
        assertEq(LPMath.sqrtWad(4e18), 2e18);
        assertEq(LPMath.sqrtWad(2e18), 1414213562373095048);
        assertEq(LPMath.sqrtWad(3000e18), 54772255750516611345);
        assertEq(LPMath.sqrtWad(1677.35e18), 40955463615981689922);
    }

    function test_sqrtWad_revertsOnOverflow() public {
        vm.expectRevert(stdError.arithmeticError);
        LPMath.sqrtWad(type(uint256).max / 1e18 + 1);
    }

    // ------------------------------------------------------------------------------- liquidityFromValue rounding

    /// @dev Rounds down: ≤ ⌊exact L⌋ (Python `Decimal`, 80 digits), short by < 1e-16 relative for these ranges.
    ///      Before the C1 follow-up the fixture case returned 5510877419214490422552, above the exact floor.
    function test_liquidityFromValue_roundsDown_fixture() public pure {
        uint256 exactFloor = 5510877419214490421863;
        uint256 l = LPMath.liquidityFromValue(10_000e18, 1677.35e18, 1600e18, 1750e18);
        assertLe(l, exactFloor);
        assertGe(l, exactFloor - exactFloor / 1e16);
    }

    function test_liquidityFromValue_roundsDown_wideLargeCapital() public pure {
        uint256 exactFloor = 4969233750778414591747521392;
        uint256 l = LPMath.liquidityFromValue(
            526993489305305903042294831267, 38381775528080424643002, 9632609096972337495600, 41845980439067228548385
        );
        assertLe(l, exactFloor);
        assertGe(l, exactFloor - exactFloor / 1e16);
    }

    // ------------------------------------------------------------------- rounding direction (checklist §2)

    /// @dev Amounts round down, Δ rounds up: same quantity, so Δ − x ∈ {0, 1, 2} wei (two directed √ and divisions).
    function test_rounding_deltaUpAmountsDown() public pure {
        (uint256 x,) = LPMath.amounts(L, 3000e18, PA, PB);
        uint256 d = LPMath.delta(L, 3000e18, PA, PB);
        assertGe(d, x);
        assertLe(d - x, 2);
        (uint256 a0,) = LPMath.amountsRaw(TickMath.getSqrtPriceAtTick(-196_000), TL, TU, LRAW);
        uint256 dr = LPMath.deltaRaw(TickMath.getSqrtPriceAtTick(-196_000), TL, TU, LRAW);
        assertGe(dr, a0);
        assertLe(dr - a0, 1);
    }

    // ------------------------------------------------------------------------------------------- regressions

    /// @dev Lane B's diff-profile counterexample (testFuzz_rounding_wadLayer args [14, 1e30, 3e21, 1e21]): L ≈ 1e12,
    ///      P 1e7 wei above Pa. The old y = L·(√P − √Pa) cancelled two WAD roots: 158270999999999841 vs exact
    ///      158272155005310631 (short by 1.155e12). Now y = L·(P − Pa)/(√P + √Pa). Exact values: Python Decimal,
    ///      100 digits. Bounds from the NatSpec of _ethBetween / _usdcBetween.
    function test_regression_amounts_largeLiquidityNearLowerBound() public pure {
        uint256 l = 999999999999999000000000000015;
        uint256 pa = 999999999999989989990;
        uint256 pb = 10999999999999889889890;
        uint256 p = 1000000000000000000000;
        uint256 xFloor = 22088150709227800356520202129;
        uint256 yFloor = 158272155005310631;
        uint256 deltaCeil = 22088150709227800356520202130;
        uint256 valueFloor = 22088150709227958628675207440479;
        uint256 sp = LPMath.sqrtWad(p); // ≈ 3.16e19

        (uint256 x, uint256 y) = LPMath.amounts(l, p, pa, pb);
        assertLe(y, yFloor, "y rounds down");
        assertLe(yFloor - y, yFloor / sp + 1, "y short by < y/sa + 1 wei");
        assertLe(x, xFloor, "x rounds down");
        assertLe(xFloor - x, xFloor * 3 / sp + 3, "x short by < x*3/sa + 3 wei");
        uint256 d = LPMath.delta(l, p, pa, pb);
        assertGe(d, deltaCeil, "delta rounds up");
        assertLe(d - deltaCeil, deltaCeil * 3 / sp + 3);
        uint256 v = LPMath.value(l, p, pa, pb);
        assertLe(v, valueFloor, "value rounds down");
        assertApproxEqRel(v, valueFloor, 1e3, "value within 1e-15");
    }

    // ---------------------------------------------------------------------------------------------- reverts

    function test_revert_invalidRange() public {
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, PB, PA));
        LPMath.amounts(L, 3000e18, PB, PA);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, 0, PB));
        LPMath.xMax(L, 0, PB);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, PA, PA));
        LPMath.gamma(L, 3000e18, PA, PA);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, PA, PA));
        LPMath.cashGamma(L, 3000e18, PA, PA);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, PB, PA));
        LPMath.stripBucketWeightSingle(L, PB, PA);
    }

    function test_revert_invalidRange_book() public {
        LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](1);
        ps[0] = LPMath.RangeWad(L, PB, PA);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, PB, PA));
        LPMath.lActive(ps, 3000e18);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidRange.selector, PB, PA));
        LPMath.stripBucketWeights(ps, new uint256[](2));
    }

    function test_revert_zeroPrice() public {
        vm.expectRevert(LPMath.LPMath__ZeroPrice.selector);
        LPMath.amounts(L, 0, PA, PB);
        vm.expectRevert(LPMath.LPMath__ZeroPrice.selector);
        LPMath.gammaUnbounded(L, 0);
        vm.expectRevert(LPMath.LPMath__ZeroPrice.selector);
        LPMath.cashGammaUnbounded(L, 0);
        vm.expectRevert(LPMath.LPMath__ZeroPrice.selector);
        LPMath.sigmaFee(1e18, L, 0);
    }

    function test_revert_liquidityFromValue_outOfRange() public {
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__PriceOutOfRange.selector, PA, PA, PB));
        LPMath.liquidityFromValue(1e18, PA, PA, PB);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__PriceOutOfRange.selector, PB, PA, PB));
        LPMath.liquidityFromValue(1e18, PB, PA, PB);
    }

    /// @dev Narrowest range (2 wei wide): the rounded-up denominator stays ≥ 1 wei, so no revert and L stays
    ///      below the exact value (5.477e37, Python `Decimal`), conservatively.
    function test_liquidityFromValue_narrowestRange_roundsDown() public pure {
        uint256 l = LPMath.liquidityFromValue(1e18, 3000e18 + 1, 3000e18, 3000e18 + 2);
        assertGt(l, 0);
        assertLe(l, 54772255750516611345710671344017842548);
    }

    function test_revert_invalidTicks() public {
        uint160 s = TickMath.getSqrtPriceAtTick(-196_000);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidTicks.selector, TU, TL));
        LPMath.amountsRaw(s, TU, TL, LRAW);
        vm.expectRevert(abi.encodeWithSelector(LPMath.LPMath__InvalidTicks.selector, TL, TL));
        LPMath.gammaRaw(s, TL, TL, LRAW);
    }

    // ------------------------------------------------------------------------------------------------- raw

    function test_priceFromSqrtPriceX96_matchesTick() public pure {
        // 1.0001^-195,000 · 1e12 = 3,401.582525304347 USDC/ETH (Python float)
        uint256 p = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(-195_000));
        assertApproxEqRel(p, 3401.582525304347e18, 1e9);
        uint256 sp = LPMath.sqrtPriceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(-195_000));
        assertApproxEqRel(sp * sp / 1e18, p, 1e6);
    }

    function test_amountsRaw_matchesSqrtPriceMath_inRange() public pure {
        uint160 s = TickMath.getSqrtPriceAtTick(-196_000);
        uint160 sa = TickMath.getSqrtPriceAtTick(TL);
        uint160 sb = TickMath.getSqrtPriceAtTick(TU);
        (uint256 a0, uint256 a1) = LPMath.amountsRaw(s, TL, TU, LRAW);
        assertEq(a0, SqrtPriceMath.getAmount0Delta(s, sb, LRAW, false));
        assertEq(a1, SqrtPriceMath.getAmount1Delta(sa, s, LRAW, false));
        assertEq(LPMath.deltaRaw(s, TL, TU, LRAW), SqrtPriceMath.getAmount0Delta(s, sb, LRAW, true), "delta rounds up");
    }

    function test_amountsRaw_outOfRange_andBounds() public pure {
        uint160 sa = TickMath.getSqrtPriceAtTick(TL);
        uint160 sb = TickMath.getSqrtPriceAtTick(TU);
        uint256 full0 = SqrtPriceMath.getAmount0Delta(sa, sb, LRAW, false);
        uint256 full1 = SqrtPriceMath.getAmount1Delta(sa, sb, LRAW, false);

        (uint256 a0, uint256 a1) = LPMath.amountsRaw(TickMath.getSqrtPriceAtTick(TL - 1000), TL, TU, LRAW);
        assertEq(a0, full0);
        assertEq(a1, 0);
        (a0, a1) = LPMath.amountsRaw(sa, TL, TU, LRAW);
        assertEq(a0, full0, "at Pa: all ETH");
        assertEq(a1, 0);
        (a0, a1) = LPMath.amountsRaw(sb, TL, TU, LRAW);
        assertEq(a0, 0, "at Pb: all USDC");
        assertEq(a1, full1);
        (a0, a1) = LPMath.amountsRaw(TickMath.getSqrtPriceAtTick(TU + 1000), TL, TU, LRAW);
        assertEq(a0, 0);
        assertEq(a1, full1);

        assertEq(LPMath.gammaRaw(sa, TL, TU, LRAW), 0);
        assertEq(LPMath.gammaRaw(sb, TL, TU, LRAW), 0);
        assertEq(LPMath.cashGammaRaw(sa, TL, TU, LRAW), 0);
        assertEq(LPMath.cashGammaRaw(sb, TL, TU, LRAW), 0);
    }

    function test_raw_matchesWadLayer() public pure {
        uint160 s = TickMath.getSqrtPriceAtTick(-196_000);
        uint256 p = LPMath.priceWadFromSqrtPriceX96(s);
        uint256 pa = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(TL));
        uint256 pb = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(TU));
        uint256 lWad = uint256(LRAW) * LPMath.LIQUIDITY_RAW_TO_WAD;

        (uint256 x, uint256 y) = LPMath.amounts(lWad, p, pa, pb);
        (uint256 a0, uint256 a1) = LPMath.amountsRaw(s, TL, TU, LRAW);
        assertApproxEqRel(a0, x, 1e9);
        assertApproxEqRel(a1 * 1e12, y, 1e9);
        assertApproxEqRel(LPMath.valueRaw(s, TL, TU, LRAW), LPMath.value(lWad, p, pa, pb), 1e9);
        assertApproxEqRel(LPMath.gammaRaw(s, TL, TU, LRAW), LPMath.gamma(lWad, p, pa, pb), 1e9);
        assertApproxEqRel(LPMath.cashGammaRaw(s, TL, TU, LRAW), LPMath.cashGamma(lWad, p, pa, pb), 1e9);
    }
}
