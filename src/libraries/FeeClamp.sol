// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {WAD} from "../interfaces/CuratedTypes.sol";

/// @title FeeClamp — the swap fee from the base fee and the trigger multiplier (B4; ARCHITECTURE §5, ICuratedHook)
/// @notice fee = clamp(⌈baseFee × min(m, maxMultiplierWad) / 1e18⌉, lo, hi), with hi = min(maxFee, MAX_LP_FEE) and
///         lo = min(minFee, hi). All fees in pips (1e6 = 100%), multipliers in WAD.
///         - Rounding: the product is rounded UP to the next whole pip only when it has a remainder (owner decision:
///           fees are LP income), then clamped. Exact products are unchanged: m = 1e18 returns exactly baseFee, and a
///           product exactly at minFee or maxFee returns that bound (3000 × 2.0 = 6000). Rounding happens before the
///           clamp, so it can never push a fee past [lo, hi].
///         - Always clamped, including m = 1x: the fail-open path can use `fee(baseFee, 1e18, …)`, which returns the
///           base fee clamped to [lo, hi] (= the base fee itself for any valid config).
///         - Total: never reverts for any input. A multiplier above the cap is capped first, so any 32-byte value the
///           trigger returns is safe. An inconsistent config (minFee > maxFee, maxFee > MAX_LP_FEE) still gives a fee
///           in [0, MAX_LP_FEE]; the hook's setters (D5) reject such configs with `isValidConfig`.
///         The hook ORs `LPFeeLibrary.OVERRIDE_FEE_FLAG` onto the result itself (D3).
library FeeClamp {
    /// @notice Upper bound for maxMultiplierWad accepted by `isValidConfig` (k ≤ 2.0; more needs a proposal, §12).
    uint256 internal constant MAX_MULTIPLIER_WAD = 2e18;

    /// @notice The fee in pips for a swap. Never reverts; result ≤ min(maxFee, MAX_LP_FEE).
    /// @param baseFee Base LP fee (pips).
    /// @param multiplierWad Trigger result (any value; capped at `maxMultiplierWad`).
    /// @param maxMultiplierWad Cap on the multiplier (HookConfig.maxMultiplierWad, lowered by guardian modes).
    /// @param minFee Lower clamp (pips).
    /// @param maxFee Upper clamp (pips); further capped at MAX_LP_FEE.
    function fee(uint24 baseFee, uint256 multiplierWad, uint256 maxMultiplierWad, uint24 minFee, uint24 maxFee)
        internal
        pure
        returns (uint24)
    {
        uint256 hi = maxFee < LPFeeLibrary.MAX_LP_FEE ? maxFee : LPFeeLibrary.MAX_LP_FEE;
        uint256 lo = minFee < hi ? minFee : hi;
        uint256 m = multiplierWad < maxMultiplierWad ? multiplierWad : maxMultiplierWad;

        uint256 f;
        if (m > uint256(LPFeeLibrary.MAX_LP_FEE) * WAD) {
            // baseFee × m / 1e18 > MAX_LP_FEE ≥ hi whenever baseFee ≥ 1: saturate (also avoids any overflow).
            f = baseFee == 0 ? 0 : hi;
        } else {
            // baseFee < 2^24 and m ≤ 1e24, so the product < 2^104: no overflow.
            f = (uint256(baseFee) * m + WAD - 1) / WAD;
        }
        if (f < lo) f = lo;
        if (f > hi) f = hi;
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint24(f); // f ≤ hi ≤ MAX_LP_FEE < 2^24
    }

    /// @notice Config check for the hook's setters (D5): minFee ≤ baseFee ≤ maxFee ≤ MAX_LP_FEE and
    ///         1e18 ≤ maxMultiplierWad ≤ 2e18.
    /// @dev The cap must be ≥ 1x (owner condition): a cap below 1x would discount every swap, including ones no rule
    ///      flagged. Turning the surcharge off is a guardian mode (SURCHARGE_MODE_OFF), not a cap below 1x.
    function isValidConfig(uint24 baseFee, uint24 minFee, uint24 maxFee, uint256 maxMultiplierWad)
        internal
        pure
        returns (bool)
    {
        return minFee <= baseFee && baseFee <= maxFee && maxFee <= LPFeeLibrary.MAX_LP_FEE && maxMultiplierWad >= WAD
            && maxMultiplierWad <= MAX_MULTIPLIER_WAD;
    }
}
