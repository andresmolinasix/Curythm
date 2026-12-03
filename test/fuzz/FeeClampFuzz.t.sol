// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {WAD} from "../../src/interfaces/CuratedTypes.sol";
import {FeeClamp} from "../../src/libraries/FeeClamp.sol";

/// @notice B4 acceptance: the fee never leaves [lo, hi] ⊆ [0, MAX_LP_FEE], for any input.
contract FeeClampFuzzTest is Test {
    function _bounds(uint24 minFee, uint24 maxFee) internal pure returns (uint256 lo, uint256 hi) {
        hi = Math.min(maxFee, LPFeeLibrary.MAX_LP_FEE);
        lo = Math.min(minFee, hi);
    }

    /// @dev Any input at all: never reverts, never exceeds the bounds or MAX_LP_FEE.
    function testFuzz_neverExceedsBounds(uint24 baseFee, uint256 m, uint256 cap, uint24 minFee, uint24 maxFee)
        public
        pure
    {
        uint24 f = FeeClamp.fee(baseFee, m, cap, minFee, maxFee);
        (uint256 lo, uint256 hi) = _bounds(minFee, maxFee);
        assertGe(f, lo);
        assertLe(f, hi);
        assertLe(f, LPFeeLibrary.MAX_LP_FEE);
        if (FeeClamp.isValidConfig(baseFee, minFee, maxFee, cap)) {
            assertGe(f, minFee);
            assertLe(f, maxFee);
        }
    }

    /// @dev Exact ceiling: equals clamp(⌈baseFee · min(m, cap) / 1e18⌉) computed with 512-bit mulDiv (Ceil).
    function testFuzz_exactCeilingThenClamp(uint24 baseFee, uint256 m, uint256 cap, uint24 minFee, uint24 maxFee)
        public
        pure
    {
        uint256 mm = Math.min(m, cap);
        (uint256 lo, uint256 hi) = _bounds(minFee, maxFee);
        // Reference without the saturation shortcut; skip products that don't fit 256 bits after division.
        vm.assume(mm <= type(uint256).max / (uint256(baseFee) + 1));
        uint256 raw = Math.mulDiv(baseFee, mm, WAD, Math.Rounding.Ceil);
        uint256 want = raw < lo ? lo : (raw > hi ? hi : raw);
        assertEq(FeeClamp.fee(baseFee, m, cap, minFee, maxFee), want);
    }

    /// @dev Inside the bounds the result is the smallest whole pip ≥ the exact product.
    function testFuzz_ceilingProperty(uint24 baseFee, uint256 m) public pure {
        baseFee = uint24(bound(baseFee, 1, LPFeeLibrary.MAX_LP_FEE));
        m = bound(m, 0, 2e18);
        uint24 f = FeeClamp.fee(baseFee, m, 2e18, 0, LPFeeLibrary.MAX_LP_FEE);
        uint256 product = uint256(baseFee) * m; // exact, in 1e-18 pips
        if (f < LPFeeLibrary.MAX_LP_FEE) {
            assertGe(uint256(f) * WAD, product, "not below the exact value");
            if (f > 0) assertLt(uint256(f - 1) * WAD, product, "smallest such pip");
        }
    }

    function testFuzz_monotoneInMultiplierAndCap(
        uint24 baseFee,
        uint256 m1,
        uint256 m2,
        uint256 cap1,
        uint256 cap2,
        uint24 minFee,
        uint24 maxFee
    ) public pure {
        if (m1 > m2) (m1, m2) = (m2, m1);
        if (cap1 > cap2) (cap1, cap2) = (cap2, cap1);
        assertLe(FeeClamp.fee(baseFee, m1, cap1, minFee, maxFee), FeeClamp.fee(baseFee, m2, cap1, minFee, maxFee));
        assertLe(FeeClamp.fee(baseFee, m2, cap1, minFee, maxFee), FeeClamp.fee(baseFee, m2, cap2, minFee, maxFee));
    }

    /// @dev Valid config: m ≤ 1x never charges more than the base fee; m ≥ 1x never less; 1x is the base fee.
    function testFuzz_validConfig_oneXIsBase(uint24 baseFee, uint24 minFee, uint24 maxFee, uint256 cap, uint256 m)
        public
        pure
    {
        maxFee = uint24(bound(maxFee, 0, LPFeeLibrary.MAX_LP_FEE));
        baseFee = uint24(bound(baseFee, 0, maxFee));
        minFee = uint24(bound(minFee, 0, baseFee));
        cap = bound(cap, WAD, 2e18);
        assertTrue(FeeClamp.isValidConfig(baseFee, minFee, maxFee, cap));
        assertEq(FeeClamp.fee(baseFee, WAD, cap, minFee, maxFee), baseFee);
        uint24 f = FeeClamp.fee(baseFee, m, cap, minFee, maxFee);
        if (m <= WAD) assertLe(f, baseFee);
        else assertGe(f, baseFee);
    }

    // ================================================================== owner conditions (B4 review)

    /// @dev m = 1e18 inside any valid config returns exactly baseFee.
    function testFuzz_oneX_exactlyBaseFee(uint24 baseFee, uint24 minFee, uint24 maxFee, uint256 cap) public pure {
        baseFee = uint24(bound(baseFee, 0, LPFeeLibrary.MAX_LP_FEE));
        maxFee = uint24(bound(maxFee, baseFee, LPFeeLibrary.MAX_LP_FEE));
        minFee = uint24(bound(minFee, 0, baseFee));
        cap = bound(cap, WAD, 2e18);
        assertEq(FeeClamp.fee(baseFee, WAD, cap, minFee, maxFee), baseFee);
    }

    /// @dev Products within one pip of a clamp bound (exact or with a remainder): the result is the exact product
    ///      when exact and inside, and never leaves [lo, hi].
    function testFuzz_nearClampBoundaries(uint24 baseFee, uint24 bound_, int256 offsetWei, bool atMax) public pure {
        baseFee = uint24(bound(baseFee, 1, 100_000));
        bound_ = uint24(bound(bound_, 1, LPFeeLibrary.MAX_LP_FEE));
        // m such that baseFee · m ≈ bound_ · 1e18 ± up to 1 pip (in 1e-18 pip units)
        offsetWei = bound(offsetWei, -1e18, 1e18);
        int256 target = int256(uint256(bound_)) * 1e18 + offsetWei;
        vm.assume(target >= 0);
        uint256 m = uint256(target) / baseFee;
        uint24 minFee = atMax ? 0 : bound_;
        uint24 maxFee = atMax ? bound_ : LPFeeLibrary.MAX_LP_FEE;
        uint24 f = FeeClamp.fee(baseFee, m, type(uint256).max, minFee, maxFee);
        assertGe(f, minFee);
        assertLe(f, maxFee);
        uint256 product = uint256(baseFee) * m;
        if (product % WAD == 0 && product / WAD >= minFee && product / WAD <= maxFee) {
            assertEq(f, product / WAD, "exact product inside the bounds is returned unchanged");
        }
    }
}
