// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @title LPMath — concentrated-liquidity position math (port of test/reference/lp_math.py, README §2–§5)
/// @notice Two layers:
///         1. **Human / WAD layer** — a line-by-line port of `lp_math.py`. Every quantity is the human value × 1e18:
///            P, Pa, Pb in USDC per ETH (the `CuratedTypes` price unit), L in human units √(ETH·USDC), ETH and USDC
///            in whole units, rates per year. Greeks are from the LP's point of view: Δ ≥ 0, Γ ≤ 0.
///         2. **Raw layer** — the same quantities for an on-chain position (`tickLower`, `tickUpper`, raw
///            `liquidity`) at a pool `sqrtPriceX96`, using v4-core `TickMath` and `SqrtPriceMath`. Pool orientation
///            is fixed by `CuratedTypes`: token0 = native ETH (18 decimals), token1 = USDC (6 decimals), so
///            P_human = (sqrtPriceX96 / 2^96)^2 · 1e12 and L_human = L_raw / 1e12.
/// @dev Rounding: token amounts and values round down (conservative NAV). Γ and cash gamma round toward zero in
///      magnitude. Results match `lp_math.py` to ~1e-15 relative on well-conditioned inputs; see the differential
///      fuzz test (`test/differential/`, profile `diff`).
///      Domain: prices must be > 0 and ranges must satisfy 0 < Pa < Pb. Prices up to ~1e30 WAD and L up to ~1e30
///      WAD are safe from overflow (all products go through 512-bit `mulDiv`).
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
    /// @dev For callers. Inside this library the same expression is written inline as `Math.sqrt(x * WAD)`:
    ///      `forge coverage` does not attribute statements that only call a same-file helper, which hid executed
    ///      lines from the coverage gate.
    function sqrtWad(uint256 x) internal pure returns (uint256) {
        return Math.sqrt(x * WAD);
    }

    function _checkRange(uint256 priceLower, uint256 priceUpper) private pure {
        if (priceLower == 0 || priceLower >= priceUpper) revert LPMath__InvalidRange(priceLower, priceUpper);
    }

    /// @dev L·(1/√a − 1/√b) for √a ≤ √b (WAD in, WAD out): ETH held by L between prices a and b.
    function _ethBetween(uint256 liquidity, uint256 sqrtA, uint256 sqrtB) private pure returns (uint256) {
        return Math.mulDiv(Math.mulDiv(liquidity, sqrtB - sqrtA, sqrtA), WAD, sqrtB);
    }

    /// @dev L / (P·√P) in WAD (magnitude of 2Γ), from P and √P both WAD.
    function _lOverP32(uint256 liquidity, uint256 price, uint256 sqrtPrice) private pure returns (uint256) {
        return Math.mulDiv(Math.mulDiv(liquidity, WAD, price), WAD, sqrtPrice);
    }

    // ------------------------------------------------------------------------- single position (human / WAD)

    /// @notice (x ETH, y USDC) held by a position (README §3.1; `lp_math.amounts`).
    /// @dev P ≤ Pa → all ETH; P ≥ Pb → all USDC.
    function amounts(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256 amountEth, uint256 amountUsdc)
    {
        _checkRange(priceLower, priceUpper);
        if (price == 0) revert LPMath__ZeroPrice();
        uint256 sa = Math.sqrt(priceLower * WAD);
        uint256 sb = Math.sqrt(priceUpper * WAD);
        if (price <= priceLower) return (_ethBetween(liquidity, sa, sb), 0);
        if (price >= priceUpper) return (0, Math.mulDiv(liquidity, sb - sa, WAD));
        uint256 sp = Math.sqrt(price * WAD);
        // Rounded √ is monotone, so sa ≤ sp ≤ sb holds here.
        return (_ethBetween(liquidity, sp, sb), Math.mulDiv(liquidity, sp - sa, WAD));
    }

    /// @notice Position value x·P + y in USDC (`lp_math.value`).
    function value(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256)
    {
        (uint256 x, uint256 y) = amounts(liquidity, price, priceLower, priceUpper);
        return Math.mulDiv(x, price, WAD) + y;
    }

    /// @notice Maximum ETH the position can hold, L·(1/√Pa − 1/√Pb) (`lp_math.x_max`).
    function xMax(uint256 liquidity, uint256 priceLower, uint256 priceUpper) internal pure returns (uint256) {
        _checkRange(priceLower, priceUpper);
        return _ethBetween(liquidity, Math.sqrt(priceLower * WAD), Math.sqrt(priceUpper * WAD));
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
        uint256 sp = Math.sqrt(price * WAD, Math.Rounding.Ceil);
        uint256 sb = Math.sqrt(priceUpper * WAD, Math.Rounding.Ceil);
        // plus > minus always: ⌊√Pa⌋ ≤ ⌈√P⌉ (Pa < P) and ⌊P/⌈√Pb⌉⌋ ≤ P/√Pb < √P ≤ ⌈√P⌉ (P < Pb), so the
        // denominator is ≥ 1 wei even for a range a few wei wide (L then rounds down coarsely, never up).
        uint256 plus = 2 * sp;
        uint256 minus = Math.sqrt(priceLower * WAD) + Math.mulDiv(price, WAD, sb);
        return Math.mulDiv(capitalUsdc, WAD, plus - minus);
    }

    /// @notice Δ = ∂V/∂P = x (ETH) (`lp_math.delta`).
    function delta(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (uint256 amountEth)
    {
        (amountEth,) = amounts(liquidity, price, priceLower, priceUpper);
    }

    /// @notice Γ = −L / (2 P^{3/2}) ignoring range bounds (`lp_math.gamma` with Pa/Pb = None).
    function gammaUnbounded(uint256 liquidity, uint256 price) internal pure returns (int256) {
        if (price == 0) revert LPMath__ZeroPrice();
        return -(_lOverP32(liquidity, price, Math.sqrt(price * WAD)) / 2).toInt256();
    }

    /// @notice Γ = −L / (2 P^{3/2}) strictly inside (Pa, Pb), 0 outside (`lp_math.gamma`).
    function gamma(uint256 liquidity, uint256 price, uint256 priceLower, uint256 priceUpper)
        internal
        pure
        returns (int256)
    {
        _checkRange(priceLower, priceUpper);
        if (!(priceLower < price && price < priceUpper)) return 0;
        return gammaUnbounded(liquidity, price);
    }

    /// @notice Cash gamma Γ·P² = −L√P/2 ignoring range bounds (`lp_math.cash_gamma` with Pa/Pb = None).
    function cashGammaUnbounded(uint256 liquidity, uint256 price) internal pure returns (int256) {
        if (price == 0) revert LPMath__ZeroPrice();
        return -(Math.mulDiv(liquidity, Math.sqrt(price * WAD), WAD) / 2).toInt256();
    }

    /// @notice Cash gamma Γ·P² = −L√P/2 strictly inside (Pa, Pb), 0 outside (`lp_math.cash_gamma`).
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

    /// @notice Frictionless LVR bound ℓ = σ²·L·√P / 4, USDC per year, in range (`lp_math.lvr_rate`).
    function lvrRate(uint256 sigma, uint256 liquidity, uint256 price) internal pure returns (uint256) {
        uint256 variance = Math.mulDiv(sigma, sigma, WAD);
        return Math.mulDiv(Math.mulDiv(variance, liquidity, WAD), Math.sqrt(price * WAD), WAD) / 4;
    }

    /// @notice Fee-implied volatility σ_fee = √(4F / (L√P)) (README §5.3; `lp_math.sigma_fee`).
    /// @param feesPerYear F, USDC per year (WAD).
    function sigmaFee(uint256 feesPerYear, uint256 liquidity, uint256 price) internal pure returns (uint256) {
        if (price == 0) revert LPMath__ZeroPrice();
        uint256 inner = Math.mulDiv(Math.mulDiv(4 * feesPerYear, WAD, liquidity), WAD, Math.sqrt(price * WAD));
        return Math.sqrt(inner * WAD);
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

    /// @notice Book Γ = −L_active / (2 P^{3/2}) (`lp_math.gamma_book`).
    function gammaBook(RangeWad[] memory positions, uint256 price) internal pure returns (int256) {
        return gammaUnbounded(lActive(positions, price), price);
    }

    /// @notice Book Δ = Σ Δ_i (ETH) (`lp_math.delta_book`; the segment sum is linear in the positions).
    function deltaBook(RangeWad[] memory positions, uint256 price) internal pure returns (uint256 total) {
        for (uint256 i; i < positions.length; ++i) {
            RangeWad memory p = positions[i];
            total += delta(p.liquidity, price, p.priceLower, p.priceUpper);
        }
    }

    /// @notice ETH per strike bucket for constant L over [kLo, kHi]: L·(1/√kLo − 1/√kHi)
    ///         (`lp_math.strip_bucket_weight_single`).
    function stripBucketWeightSingle(uint256 liquidity, uint256 strikeLower, uint256 strikeUpper)
        internal
        pure
        returns (uint256)
    {
        _checkRange(strikeLower, strikeUpper);
        return _ethBetween(liquidity, Math.sqrt(strikeLower * WAD), Math.sqrt(strikeUpper * WAD));
    }

    /// @notice ETH per strike bucket W_k = ∫ L(K) d(−1/√K) over [edges[k], edges[k+1]] (README §4;
    ///         `lp_math.strip_bucket_weights`). Returns `edges.length − 1` buckets (none for fewer than 2 edges).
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
            uint256 w;
            for (uint256 i; i < positions.length; ++i) {
                RangeWad memory p = positions[i];
                uint256 a = Math.max(p.priceLower, edges[k]);
                uint256 b = Math.min(p.priceUpper, edges[k + 1]);
                if (b > a) w += _ethBetween(p.liquidity, Math.sqrt(a * WAD), Math.sqrt(b * WAD));
            }
            weights[k] = w;
        }
    }

    // ------------------------------------------------------------------------------- raw (on-chain) layer

    /// @notice USDC per ETH × 1e18 from a pool `sqrtPriceX96` (`lp_math.sqrtpx96_to_price`, ETH/USDC 18/6).
    function priceWadFromSqrtPriceX96(uint160 sqrtPriceX96) internal pure returns (uint256) {
        // (s / 2^96)^2 · 1e12 · 1e18, split so nothing overflows 256 bits.
        return Math.mulDiv(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q96), 1e30, Q96);
    }

    /// @notice √P (USDC per ETH, human) × 1e18 from a pool `sqrtPriceX96`: s / 2^96 · 1e6 · 1e18.
    function sqrtPriceWadFromSqrtPriceX96(uint160 sqrtPriceX96) internal pure returns (uint256) {
        return Math.mulDiv(sqrtPriceX96, 1e24, Q96);
    }

    /// @notice Raw token amounts (ETH wei, USDC 1e6) of `liquidity` over [tickLower, tickUpper] at `sqrtPriceX96`,
    ///         rounded down, via v4 `SqrtPriceMath`. Same branch rule as `amounts` (at Pa: all ETH; at Pb: all USDC).
    function amountsRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        if (tickLower >= tickUpper) revert LPMath__InvalidTicks(tickLower, tickUpper);
        uint160 sa = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 sb = TickMath.getSqrtPriceAtTick(tickUpper);
        if (sqrtPriceX96 <= sa) {
            amount0 = SqrtPriceMath.getAmount0Delta(sa, sb, liquidity, false);
        } else if (sqrtPriceX96 >= sb) {
            amount1 = SqrtPriceMath.getAmount1Delta(sa, sb, liquidity, false);
        } else {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, sb, liquidity, false);
            amount1 = SqrtPriceMath.getAmount1Delta(sa, sqrtPriceX96, liquidity, false);
        }
    }

    /// @notice Position Δ in ETH × 1e18 (= amount0 in wei).
    function deltaRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (uint256 amountEth)
    {
        (amountEth,) = amountsRaw(sqrtPriceX96, tickLower, tickUpper, liquidity);
    }

    /// @notice Position value in USDC × 1e18 at the pool price: amount0·P + amount1 (rounded down).
    function valueRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (uint256)
    {
        (uint256 amount0, uint256 amount1) = amountsRaw(sqrtPriceX96, tickLower, tickUpper, liquidity);
        return Math.mulDiv(amount0, priceWadFromSqrtPriceX96(sqrtPriceX96), WAD) + amount1 * USDC_RAW_TO_WAD;
    }

    /// @notice Γ (ETH per USDC/ETH, × 1e18) strictly inside the tick range, 0 outside. Uses √P straight from
    ///         `sqrtPriceX96` (no re-rooting).
    function gammaRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (int256)
    {
        if (!_inRangeRaw(sqrtPriceX96, tickLower, tickUpper)) return 0;
        uint256 lWad = uint256(liquidity) * LIQUIDITY_RAW_TO_WAD;
        uint256 l = _lOverP32(lWad, priceWadFromSqrtPriceX96(sqrtPriceX96), sqrtPriceWadFromSqrtPriceX96(sqrtPriceX96));
        return -(l / 2).toInt256();
    }

    /// @notice Cash gamma −L√P/2 (USDC, × 1e18) strictly inside the tick range, 0 outside:
    ///         −L_raw · s · 1e12 / 2^97, exact up to one floor.
    function cashGammaRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, uint128 liquidity)
        internal
        pure
        returns (int256)
    {
        if (!_inRangeRaw(sqrtPriceX96, tickLower, tickUpper)) return 0;
        return -Math.mulDiv(liquidity, uint256(sqrtPriceX96) * 1e12, 2 * Q96).toInt256();
    }

    function _inRangeRaw(uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper) private pure returns (bool) {
        if (tickLower >= tickUpper) revert LPMath__InvalidTicks(tickLower, tickUpper);
        return
            TickMath.getSqrtPriceAtTick(tickLower) < sqrtPriceX96
                && sqrtPriceX96 < TickMath.getSqrtPriceAtTick(tickUpper);
    }
}
