// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {LPMath} from "../../src/libraries/LPMath.sol";

/// @notice C1 property fuzz: value identity, Greek signs, Δ monotone in P, continuity at the bounds, and agreement
///         between the raw (tick / sqrtPriceX96) layer and the WAD layer.
contract LPMathFuzzTest is Test {
    struct Range {
        uint256 l;
        uint256 pa;
        uint256 pb;
    }

    function _range(uint256 l, uint256 pa, uint256 widthBps) internal pure returns (Range memory r) {
        r.l = bound(l, 1e15, 1e30); // 0.001 .. 1e12 human
        r.pa = bound(pa, 100e18, 100_000e18);
        r.pb = r.pa + r.pa * bound(widthBps, 1, 100_000) / 10_000; // 0.01% .. 10x wider
    }

    function testFuzz_value_isXTimesPPlusY(uint256 l, uint256 pa, uint256 w, uint256 p) public pure {
        Range memory r = _range(l, pa, w);
        p = bound(p, r.pa / 2, r.pb * 2);
        (uint256 x, uint256 y) = LPMath.amounts(r.l, p, r.pa, r.pb);
        assertEq(LPMath.value(r.l, p, r.pa, r.pb), x * p / 1e18 + y);
        assertLe(x, LPMath.xMax(r.l, r.pa, r.pb));
    }

    function testFuzz_greekSigns(uint256 l, uint256 pa, uint256 w, uint256 p) public pure {
        Range memory r = _range(l, pa, w);
        p = bound(p, r.pa / 2, r.pb * 2);
        assertLe(LPMath.gamma(r.l, p, r.pa, r.pb), 0);
        assertLe(LPMath.cashGamma(r.l, p, r.pa, r.pb), 0);
        assertGe(LPMath.lvrRate(0.6e18, r.l, p), 0);
    }

    function testFuzz_delta_nonIncreasingInPrice(uint256 l, uint256 pa, uint256 w, uint256 p1, uint256 p2) public pure {
        Range memory r = _range(l, pa, w);
        p1 = bound(p1, r.pa / 2, r.pb * 2);
        p2 = bound(p2, p1, r.pb * 2);
        assertGe(LPMath.delta(r.l, p1, r.pa, r.pb), LPMath.delta(r.l, p2, r.pa, r.pb));
    }

    /// @dev Value is continuous at Pa and Pb: one wei away changes the value by at most a relative 1e-12.
    function testFuzz_value_continuousAtBounds(uint256 l, uint256 pa, uint256 w) public pure {
        Range memory r = _range(l, pa, w);
        assertApproxEqRel(LPMath.value(r.l, r.pa + 1, r.pa, r.pb), LPMath.value(r.l, r.pa, r.pa, r.pb), 1e6, "at Pa");
        assertApproxEqRel(LPMath.value(r.l, r.pb - 1, r.pa, r.pb), LPMath.value(r.l, r.pb, r.pa, r.pb), 1e6, "at Pb");
    }

    function testFuzz_liquidityFromValue_roundTrip(uint256 v, uint256 pa, uint256 w, uint256 p) public pure {
        Range memory r = _range(1e18, pa, w);
        vm.assume(r.pb - r.pa > 2);
        p = bound(p, r.pa + 1, r.pb - 1);
        v = bound(v, 1e18, 1e30);
        uint256 l = LPMath.liquidityFromValue(v, p, r.pa, r.pb);
        assertApproxEqRel(LPMath.value(l, p, r.pa, r.pb), v, 1e9);
    }

    function testFuzz_deltaBook_isSumOfDeltas(uint256 seed, uint256 p) public pure {
        LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](3);
        uint256 sum;
        p = bound(p, 500e18, 10_000e18);
        for (uint256 i; i < 3; ++i) {
            Range memory r = _range(
                uint256(keccak256(abi.encode(seed, i, 0))),
                uint256(keccak256(abi.encode(seed, i, 1))) % 10_000e18,
                uint256(keccak256(abi.encode(seed, i, 2)))
            );
            ps[i] = LPMath.RangeWad(r.l, r.pa, r.pb);
            sum += LPMath.delta(r.l, p, r.pa, r.pb);
        }
        assertEq(LPMath.deltaBook(ps, p), sum);
    }

    /// @dev The strip buckets partition the ETH a position can hold: over edges spanning [Pa, Pb] they sum to xMax.
    function testFuzz_stripBuckets_sumToXMax(uint256 l, uint256 pa, uint256 w, uint256 cut) public pure {
        Range memory r = _range(l, pa, w);
        LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](1);
        ps[0] = LPMath.RangeWad(r.l, r.pa, r.pb);
        uint256[] memory edges = new uint256[](3);
        (edges[0], edges[1], edges[2]) = (r.pa / 2, bound(cut, r.pa, r.pb), r.pb * 2);
        uint256[] memory b = LPMath.stripBucketWeights(ps, edges);
        uint256 xMax = LPMath.xMax(r.l, r.pa, r.pb);
        assertApproxEqAbs(b[0] + b[1], xMax, xMax / 1e9 + 2); // + 2 wei: one floor per bucket
    }

    function testFuzz_raw_matchesWadLayer(int24 tl, uint24 width, int24 t, uint128 lraw) public pure {
        tl = int24(bound(tl, -276_000, -161_000));
        int24 tu = tl + int24(uint24(bound(width, 10, 20_000)));
        t = int24(bound(t, tl - 2000, tu + 2000));
        lraw = uint128(bound(lraw, 1e12, 1e27));
        uint160 s = TickMath.getSqrtPriceAtTick(t);
        uint256 p = LPMath.priceWadFromSqrtPriceX96(s);
        uint256 pa = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(tl));
        uint256 pb = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(tu));
        uint256 lWad = uint256(lraw) * LPMath.LIQUIDITY_RAW_TO_WAD;

        (uint256 x, uint256 y) = LPMath.amounts(lWad, p, pa, pb);
        (uint256 a0, uint256 a1) = LPMath.amountsRaw(s, tl, tu, lraw);
        uint256 xMax = LPMath.xMax(lWad, pa, pb);
        uint256 yMax = xMax * pb / 1e18;
        // Compare against the position's scale: in-range amounts are differences, so relative error is measured
        // against the full-range amount (plus rounding of the raw amounts to whole wei / USDC units).
        assertApproxEqAbs(a0, x, xMax / 1e9 + 2, "amount0");
        assertApproxEqAbs(a1 * 1e12, y, yMax / 1e9 + 2e12, "amount1");
        if (t != tl && t != tu) {
            assertApproxEqRel(LPMath.gammaRaw(s, tl, tu, lraw), LPMath.gamma(lWad, p, pa, pb), 1e9, "gamma");
            assertApproxEqRel(LPMath.cashGammaRaw(s, tl, tu, lraw), LPMath.cashGamma(lWad, p, pa, pb), 1e9, "cashGamma");
        }
    }

    /// @dev sqrtWad(x) = ⌊√(x·1e18)⌋ exactly: r² ≤ n < (r+1)², written as n − r² ≤ 2r to avoid overflow.
    function testFuzz_sqrtWad_isFloorSqrt(uint256 x) public pure {
        x = bound(x, 0, type(uint256).max / 1e18);
        uint256 n = x * 1e18;
        uint256 r = LPMath.sqrtWad(x);
        assertLe(r * r, n);
        assertLe(n - r * r, 2 * r);
    }
}
