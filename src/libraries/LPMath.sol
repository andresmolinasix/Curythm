// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @title LPMath — concentrated-liquidity position math (port of test/reference/lp_math.py, README §2–§5)
/// @notice Two layers:
///         1. **Human / WAD layer** — a port of `lp_math.py`. Every quantity is the human value × 1e18: P, Pa, Pb in
///            USDC per ETH (the `CuratedTypes` price unit), L in human units √(ETH·USDC), ETH and USDC in whole
///            units, rates per year. Greeks are from the LP's point of view: Δ ≥ 0, Γ ≤ 0.
///         2. **Raw layer** — the same quantities for an on-chain position (`tickLower`, `tickUpper`, raw
///            `liquidity`) at a pool `sqrtPriceX96`, using v4-core `TickMath` and `SqrtPriceMath`. Pool orientation
///            is fixed by `CuratedTypes`: token0 = native ETH (18 decimals), token1 = USDC (6 decimals), so
///            P_human = (sqrtPriceX96 / 2^96)^2 · 1e12 and L_human = L_raw / 1e12.
/// @dev ROUNDING (design/review_checklist.md §2 Maths). Every √ and division is rounded in a stated direction:
///      - **Down** (in favour of the vault): token amounts, `value`, `xMax`, `liquidityFromValue`, `amountsRaw`,
///        `valueRaw`, and the price conversions they use.
///      - **Toward the larger magnitude** (overstate risk): Δ (`delta`, `deltaBook`, `deltaRaw`), Γ (`gamma*`,
///        `gammaBook`), cash gamma (`cashGamma*`) and the strip bucket weights (a decomposition of Δ by strike).
///      - **Up** (a cost, overstated): `lvrRate`. Floor (a metric): `sigmaFee`. `lActive` is exact.
///      Products and divisions use v4-core `FullMath` (`mulDiv` / `mulDivRoundingUp`); √ uses OZ `Math.sqrt` (v4-core
///      has none). Results match `lp_math.py` to ~1e-15 relative on well-conditioned inputs (`diff/`, profile `diff`).
///      Domain: prices must be > 0 and ranges must satisfy 0 < Pa < Pb. Prices and L up to ~1e30 WAD are safe from
///      overflow (512-bit `mulDiv`).
library LPMath {
    using SafeCast for uint256;

    /// @notice A range in human / WAD units.
    struct RangeWad {
        uint256 liquidity; // L, human units × 1e18
        uint256 priceLower; // Pa, USDC per ETH × 1e18
        uint256 priceUpper; // Pb, USDC per ETH × 1e18
    }

    /// @notice Range bounds are not 0 < Pa < Pb.
    error LPMath__InvalidRange(uint256 priceLower, uint256 priceUpper);
    /// @notice A price of zero was passed where a positive price is required.
    error LPMath__ZeroPrice();
    /// @notice `liquidityFromValue` needs Pa < P < Pb.
    error LPMath__PriceOutOfRange(uint256 price, uint256 priceLower, uint256 priceUpper);
    /// @notice Tick bounds are not tickLower < tickUpper.
    error LPMath__InvalidTicks(int24 tickLower, int24 tickUpper);

    uint256 internal constant WAD = 1e18;
    uint256 internal constant Q96 = 2 ** 96;
    /// @dev L_human × 1e18 = L_raw × 1e6 for an 18/6-decimal pool (L_human = L_raw / 10^((18 + 6) / 2)).
    uint256 internal constant LIQUIDITY_RAW_TO_WAD = 1e6;
    /// @dev USDC raw (1e6) → WAD.
    uint256 internal constant USDC_RAW_TO_WAD = 1e12;

    // ------------------------------------------------------------------------------------------------ helpers

    /// @notice √x for a WAD value, as a WAD value (floor).
    function sqrtWad(uint256 x) internal pure returns (uint256) {
        return Math.sqrt(x * WAD);
    }

    /// @dev √x for a WAD value, as a WAD value, rounded up or down.
    function _sqrt(uint256 x, bool up) private pure returns (uint256) {
        return Math.sqrt(x * WAD, up ? Math.Rounding.Ceil : Math.Rounding.Floor);
    }

    function _mulDiv(uint256 a, uint256 b, uint256 d, bool up) private pure returns (uint256) {
        return up ? FullMath.mulDivRoundingUp(a, b, d) : FullMath.mulDiv(a, b, d);
    }

    function _checkRange(uint256 priceLower, uint256 priceUpper) private pure {
        if (priceLower == 0 || priceLower >= priceUpper) revert LPMath__InvalidRange(priceLower, priceUpper);
    }

    /// @dev L·(1/√a − 1/√b) for prices a < b (WAD): ETH held by L between a and b, written without cancellation as
    ///      L·(b − a) / (√a·√b·(√a + √b)): (b − a) is exact and the roots only appear in products and sums.
    ///      x_wad = L·(b − a)·1e36 / (sa·sb·(sa + sb)) with sa, sb the WAD roots (≥ 1e9).
    ///      Down (amounts): roots rounded up, divisions down ⇒ x ≤ exact, short by < x·3/sa + 3 wei.
    ///      Up (Δ, strip weights): roots rounded down, divisions up ⇒ x ≥ exact, over by < x·3/sa + 3 wei.
    ///      (Each root is off by < 1 unit: relative < 1/sa + 1/sb + 1/(sa + sb) ≤ 3/sa; the three divisions add < 1,
    ///      < 1 and ≤ 1 wei.) For P ≥ 1 USDC/ETH (sa ≥ 1e18) that is < 3e-18 relative.
    function _ethBetween(uint256 liquidity, uint256 a, uint256 b, bool up) private pure returns (uint256) {
        uint256 sa = _sqrt(a, !up);
        uint256 sb = _sqrt(b, !up);
        uint256 t = _mulDiv(liquidity, (b - a) * WAD, sa, up);
        t = _mulDiv(t, WAD, sb, up);
        return _mulDiv(t, 1, sa + sb, up);
    }

    /// @dev L·(√b − √a) for prices a < b (WAD): USDC held by L between a and b, written without cancellation as
    ///      L·(b − a) / (√a + √b); y_wad = L·(b − a) / (sa + sb). Down: roots up, division down ⇒ y ≤ exact, short by
    ///      < y/sa + 1 wei. Up: roots down, division up ⇒ y ≥ exact, over by < y/sa + 1 wei.
    function _usdcBetween(uint256 liquidity, uint256 a, uint256 b, bool up) private pure returns (uint256) {
        return _mulDiv(liquidity, b - a, _sqrt(a, !up) + _sqrt(b, !up), up);
    }

    /// @dev |Γ| = L / (2·P·√P) in WAD, rounded up (P and √P are the caller's, already rounded down or exact).
    function _gammaMagnitude(uint256 liquidity, uint256 price, uint256 sqrtPrice) private pure returns (uint256) {
        uint256 twice = FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(liquidity, WAD, price), WAD, sqrtPrice);
        return (twice + 1) / 2;
    }

    // ------------------------------------------------------------------------- single position (human / WAD)

    /// @notice (x ETH, y USDC) held by a position, both rounded down (README §3.1; `lp_math.amounts`).
    /// @dev P ≤ Pa → all ETH; P ≥ Pb → all USDC.
    function amounts(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256 amountEth, uint256 amountUsdc)
    {
        _checkRange(priceLower, priceUpper);
        if (price == 0) revert LPMath__ZeroPrice();
        if (price <= priceLower) return (_ethBetween(liquidity, priceLower, priceUpper, false), 0);
        if (price >= priceUpper) return (0, _usdcBetween(liquidity, priceLower, priceUpper, false));
        return (_ethBetween(liquidity, price, priceUpper, false), _usdcBetween(liquidity, priceLower, price, false));
    }

    /// @notice Position value x·P + y in USDC, rounded down (`lp_math.value`).
    function value(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256)
    {
        (uint256 x, uint256 y) = amounts(liquidity, price, priceLower, priceUpper);
        return FullMath.mulDiv(x, price, WAD) + y;
    }

    /// @notice Maximum ETH the position can hold, L·(1/√Pa − 1/√Pb), rounded down (`lp_math.x_max`).
    function xMax(uint256 liquidity, uint256 priceLower, uint256 priceUpper) internal pure returns (uint256) {
        _checkRange(priceLower, priceUpper);
        return _ethBetween(liquidity, priceLower, priceUpper, false);
    }

    /// @notice L for an in-range deposit of `capitalUsdc` at `price`: V0 / (2√P0 − √Pa − P0/√Pb)
    ///         (README §3.1; `lp_math.liquidity_from_value`).
    /// @dev Rounds DOWN (it sizes deposits): the denominator is an upper bound of the exact one (√P and √Pb rounded
    ///      up, √Pa and P/√Pb rounded down) and the final division floors. Result ≤ ⌊exact L⌋. The denominator D
    ///      exceeds the exact one by < 5 wei (2⌈√P⌉ < 2, ⌊√Pa⌋ < 1, ⌊P/⌈√Pb⌉⌋ < 1 + P/Pb), so the shortfall is
    ///      < L · 5 / D + 1 wei: ~1e-15 relative for a 0.1% range at 100 USDC/ETH, less for wider ranges.
    function liquidityFromValue(uint256 capitalUsdc, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256)
    {
        _checkRange(priceLower, priceUpper);
        if (!(priceLower < price && price < priceUpper)) {
            revert LPMath__PriceOutOfRange(price, priceLower, priceUpper);
        }
        // plus > minus always: ⌊√Pa⌋ ≤ ⌈√P⌉ (Pa < P) and ⌊P/⌈√Pb⌉⌋ ≤ P/√Pb < √P ≤ ⌈√P⌉ (P < Pb), so the
        // denominator is ≥ 1 wei even for a range a few wei wide (L then rounds down coarsely, never up).
        uint256 plus = 2 * _sqrt(price, true);
        uint256 minus = _sqrt(priceLower, false) + FullMath.mulDiv(price, WAD, _sqrt(priceUpper, true));
        return FullMath.mulDiv(capitalUsdc, WAD, plus - minus);
    }

    /// @notice Δ = ∂V/∂P = x (ETH), rounded UP (risk) (`lp_math.delta`).
    function delta(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256)
    {
        _checkRange(priceLower, priceUpper);
        if (price == 0) revert LPMath__ZeroPrice();
        if (price >= priceUpper) return 0;
        return _ethBetween(liquidity, Math.max(price, priceLower), priceUpper, true);
    }

    /// @notice Γ = −L / (2 P^{3/2}) ignoring range bounds, magnitude rounded UP (`lp_math.gamma` with Pa/Pb = None).
    function gammaUnbounded(uint256 liquidity, uint256 price) internal pure returns (int256) {
        if (price == 0) revert LPMath__ZeroPrice();
        return -_gammaMagnitude(liquidity, price, _sqrt(price, false)).toInt256();
    }

    /// @notice Γ = −L / (2 P^{3/2}) strictly inside (Pa, Pb), 0 outside; magnitude rounded UP (`lp_math.gamma`).
    function gamma(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (int256)
    {
        _checkRange(priceLower, priceUpper);
        if (!(priceLower < price && price < priceUpper)) return 0;
        return gammaUnbounded(liquidity, price);
    }

    /// @notice Cash gamma Γ·P² = −L√P/2 ignoring range bounds, magnitude rounded UP
    ///         (`lp_math.cash_gamma` with Pa/Pb = None).
    function cashGammaUnbounded(uint256 liquidity, uint256 price) internal pure returns (int256) {
        if (price == 0) revert LPMath__ZeroPrice();
        return -((FullMath.mulDivRoundingUp(liquidity, _sqrt(price, true), WAD) + 1) / 2).toInt256();
    }

    /// @notice Cash gamma Γ·P² = −L√P/2 strictly inside (Pa, Pb), 0 outside; magnitude rounded UP
    ///         (`lp_math.cash_gamma`).
    function cashGamma(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (int256)
    {
        _checkRange(priceLower, priceUpper);
        if (!(priceLower < price && price < priceUpper)) return 0;
        return cashGammaUnbounded(liquidity, price);
    }

    // ----------------------------------------------------------------------------------------- income / cost

    /// @notice Frictionless LVR bound ℓ = σ²·L·√P / 4, USDC per year, in range, rounded UP (a cost, overstated)
    ///         (`lp_math.lvr_rate`).
    function lvrRate(uint256 sigma, uint256 liquidity, uint256 price) internal pure returns (uint256) {
        uint256 variance = FullMath.mulDivRoundingUp(sigma, sigma, WAD);
        uint256 fourTimes =
            FullMath.mulDivRoundingUp(FullMath.mulDivRoundingUp(variance, liquidity, WAD), _sqrt(price, true), WAD);
        return (fourTimes + 3) / 4;
    }

    /// @notice Fee-implied volatility σ_fee = √(4F / (L√P)) (README §5.3; `lp_math.sigma_fee`).
    /// @param feesPerYear F, USDC per year (WAD).
    function sigmaFee(uint256 feesPerYear, uint256 liquidity, uint256 price) internal pure returns (uint256) {
        if (price == 0) revert LPMath__ZeroPrice();
        uint256 inner = FullMath.mulDiv(FullMath.mulDiv(4 * feesPerYear, WAD, liquidity), WAD, sqrtWad(price));
        return sqrtWad(inner);
    }

    // ---------------------------------------------------------------------------------------- book (several)

    /// @notice Active liquidity at P: Σ L over positions with Pa ≤ P < Pb (`lp_math.l_active`, half-open).
    function lActive(RangeWad[] memory positions, uint256 price) internal pure returns (uint256 total) {
        for (uint256 i; i < positions.length; ++i) {
            RangeWad memory p = positions[i];
            _checkRange(p.priceLower, p.priceUpper);
            if (p.priceLower <= price && price < p.priceUpper) total += p.liquidity;
        }
    }

    /// @notice Book Γ = −L_active / (2 P^{3/2}), magnitude rounded UP (`lp_math.gamma_book`).
    function gammaBook(RangeWad[] memory positions, uint256 price) internal pure returns (int256) {
        return gammaUnbounded(lActive(positions, price), price);
    }

    /// @notice Book Δ = Σ Δ_i (ETH), each rounded UP (`lp_math.delta_book`; the segment sum is linear in the
    ///         positions).
    function deltaBook(RangeWad[] memory positions, uint256 price) internal pure returns (uint256 total) {
        for (uint256 i; i < positions.length; ++i) {
            RangeWad memory p = positions[i];
            total += delta(p.liquidity, price, p.priceLower, p.priceUpper);
        }
    }

    /// @notice ETH per strike bucket for constant L over [kLo, kHi]: L·(1/√kLo − 1/√kHi), rounded UP (risk)
    ///         (`lp_math.strip_bucket_weight_single`).
    function stripBucketWeightSingle(uint256 liquidity, uint256 strikeLower, uint256 strikeUpper)
        internal
        pure
        returns (uint256)
    {
        _checkRange(strikeLower, strikeUpper);
        return _ethBetween(liquidity, strikeLower, strikeUpper, true);
    }

    /// @notice ETH per strike bucket W_k = ∫ L(K) d(−1/√K) over [edges[k], edges[k+1]] (README §4;
    ///         `lp_math.strip_bucket_weights`), each term rounded UP (risk). Returns `edges.length − 1` buckets
    ///         (none for fewer than 2 edges).
    ///         A bucket with non-increasing edges weighs 0, as in the reference.
    function stripBucketWeights(RangeWad[] memory positions, uint256[] memory edges)
        internal
        pure
        returns (uint256[] memory weights)
    {
        if (edges.length < 2) return new uint256[](0);
        weights = new uint256[](edges.length - 1);
        for (uint256 i; i < positions.length; ++i) {
            _checkRange(positions[i].priceLower, positions[i].priceUpper);
        }
        for (uint256 k; k < weights.length; ++k) {
            uint256 w = 0;
            for (uint256 i; i < positions.length; ++i) {
                RangeWad memory p = positions[i];
                uint256 a = Math.max(p.priceLower, edges[k]);
                uint256 b = Math.min(p.priceUpper, edges[k + 1]);
                if (b > a) w += _ethBetween(p.liquidity, a, b, true);
            }
            weights[k] = w;
        }
    }

    // ------------------------------------------------------------------------------- raw (on-chain) layer

    /// @notice USDC per ETH × 1e18 from a pool `sqrtPriceX96`, rounded down (`lp_math.sqrtpx96_to_price`, 18/6).
    function priceWadFromSqrtPriceX96(uint160 sqrtPriceX96) internal pure returns (uint256) {
        // (s / 2^96)^2 · 1e12 · 1e18, split so nothing overflows 256 bits.
        return FullMath.mulDiv(FullMath.mulDiv(sqrtPriceX96, sqrtPriceX96, Q96), 1e30, Q96);
    }

    /// @notice √P (USDC per ETH, human) × 1e18 from a pool `sqrtPriceX96`: s / 2^96 · 1e6 · 1e18, rounded down.
    function sqrtPriceWadFromSqrtPriceX96(uint160 sqrtPriceX96) internal pure returns (uint256) {
        return FullMath.mulDiv(sqrtPriceX96, 1e24, Q96);
    }

    /// @notice Raw token amounts (ETH wei, USDC 1e6) of `liquidity` over [tickLower, tickUpper] at `sqrtPriceX96`,
    ///         rounded down, via v4 `SqrtPriceMath` at `TickMath` prices — what the pool pays out on removal. Same
    ///         branch rule as `amounts` (at Pa: all ETH; at Pb: all USDC).
    function amountsRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        return _amountsRaw(sqrtPriceX96, tickLower, tickUpper, liquidity, false);
    }

    function _amountsRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity, bool up)
        private
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        if (tickLower >= tickUpper) revert LPMath__InvalidTicks(tickLower, tickUpper);
        return amountsRawAt(
            sqrtPriceX96, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), liquidity, up
        );
    }

    /// @notice Raw token amounts with the range given as sqrt prices (callers that already hold them, e.g. the
    ///         RiskEngine, skip two `TickMath` calls). `roundUp` false: what the pool pays out (amounts, NAV);
    ///         true: Δ for risk. Requires 0 < sqrtPriceLowerX96 < sqrtPriceUpperX96 (from `TickMath`).
    function amountsRawAt(
        uint160 sqrtPriceX96,
        uint160 sqrtPriceLowerX96,
        uint160 sqrtPriceUpperX96,
        uint128 liquidity,
        bool roundUp
    ) internal pure returns (uint256 amount0, uint256 amount1) {
        if (sqrtPriceX96 <= sqrtPriceLowerX96) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPriceLowerX96, sqrtPriceUpperX96, liquidity, roundUp);
        } else if (sqrtPriceX96 >= sqrtPriceUpperX96) {
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtPriceLowerX96, sqrtPriceUpperX96, liquidity, roundUp);
        } else {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, sqrtPriceUpperX96, liquidity, roundUp);
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtPriceLowerX96, sqrtPriceX96, liquidity, roundUp);
        }
    }

    /// @notice Position Δ in ETH × 1e18 (= amount0 in wei), rounded UP (risk).
    function deltaRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (uint256 amountEth)
    {
        (amountEth,) = _amountsRaw(sqrtPriceX96, tickLower, tickUpper, liquidity, true);
    }

    /// @notice Position value in USDC × 1e18 at the pool price: amount0·P + amount1, rounded down.
    function valueRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (uint256)
    {
        (uint256 amount0, uint256 amount1) = amountsRaw(sqrtPriceX96, tickLower, tickUpper, liquidity);
        return FullMath.mulDiv(amount0, priceWadFromSqrtPriceX96(sqrtPriceX96), WAD) + amount1 * USDC_RAW_TO_WAD;
    }

    /// @notice Γ (ETH per USDC/ETH, × 1e18) strictly inside the tick range, 0 outside; magnitude rounded UP. Uses P
    ///         and √P from `sqrtPriceX96` rounded down (no re-rooting), which only enlarges |Γ|.
    function gammaRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (int256)
    {
        if (!_inRangeRaw(sqrtPriceX96, tickLower, tickUpper)) return 0;
        uint256 lWad = uint256(liquidity) * LIQUIDITY_RAW_TO_WAD;
        return -_gammaMagnitude(
                lWad, priceWadFromSqrtPriceX96(sqrtPriceX96), sqrtPriceWadFromSqrtPriceX96(sqrtPriceX96)
            )
            .toInt256();
    }

    /// @notice Cash gamma −L√P/2 (USDC, × 1e18) strictly inside the tick range, 0 outside:
    ///         −⌈L_raw · s · 1e12 / 2^97⌉ (magnitude rounded UP, otherwise exact).
    function cashGammaRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (int256)
    {
        if (!_inRangeRaw(sqrtPriceX96, tickLower, tickUpper)) return 0;
        return -FullMath.mulDivRoundingUp(liquidity, uint256(sqrtPriceX96) * 1e12, 2 * Q96).toInt256();
    }

    function _inRangeRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper) private pure returns (bool) {
        if (tickLower >= tickUpper) revert LPMath__InvalidTicks(tickLower, tickUpper);
        return
            TickMath.getSqrtPriceAtTick(tickLower) < sqrtPriceX96
                && sqrtPriceX96 < TickMath.getSqrtPriceAtTick(tickUpper);
    }
}
