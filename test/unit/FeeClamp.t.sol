// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

import {WAD} from "../../src/interfaces/CuratedTypes.sol";
import {FeeClamp} from "../../src/libraries/FeeClamp.sol";

/// @dev External wrapper: lets tests measure gas and pass arbitrary inputs.
contract FeeClampHarness {
    function fee(uint24 baseFee, uint256 m, uint256 cap, uint24 minFee, uint24 maxFee) external pure returns (uint24) {
        return FeeClamp.fee(baseFee, m, cap, minFee, maxFee);
    }

    function feeGas(uint24 baseFee, uint256 m, uint256 cap, uint24 minFee, uint24 maxFee)
        external
        view
        returns (uint24 f, uint256 used)
    {
        uint256 g = gasleft();
        f = FeeClamp.fee(baseFee, m, cap, minFee, maxFee);
        used = g - gasleft();
    }

    function isValidConfig(uint24 baseFee, uint24 minFee, uint24 maxFee, uint256 cap) external pure returns (bool) {
        return FeeClamp.isValidConfig(baseFee, minFee, maxFee, cap);
    }
}

contract FeeClampTest is Test {
    uint24 internal constant BASE = 3000;
    uint24 internal constant MIN = 2700; // 0.9x
    uint24 internal constant MAX = 6000; // 2x
    uint256 internal constant CAP = 2e18;

    FeeClampHarness internal h;

    function setUp() public {
        h = new FeeClampHarness();
    }

    function _f(uint256 m) internal view returns (uint24) {
        return h.fee(BASE, m, CAP, MIN, MAX);
    }

    // ================================================================== worked values

    function test_workedValues() public view {
        assertEq(_f(WAD), 3000, "1x");
        assertEq(_f(2e18), 6000, "2x");
        assertEq(_f(1.5e18), 4500, "1.5x");
        assertEq(_f(0.9e18), 2700, "0.9x = minFee");
        assertEq(_f(0.8e18), 2700, "0.8x floored at minFee");
        assertEq(_f(0), 2700, "0x floored at minFee");
        assertEq(_f(2.5e18), 6000, "above cap");
        assertEq(_f(type(uint256).max), 6000, "uint256 max");
    }

    function test_capLowerThanMaxFee() public view {
        // Guardian REDUCED mode: cap 1.5x
        assertEq(h.fee(BASE, 2e18, 1.5e18, MIN, MAX), 4500);
        // Cap below 1x (not a valid config, still total): every swap at most cap × base, floored at minFee.
        assertEq(h.fee(BASE, 2e18, 0.95e18, MIN, MAX), 2850);
        assertEq(h.fee(BASE, 2e18, 0, MIN, MAX), 2700);
    }

    // ================================================================== rounding (ceil)

    function test_rounding_up() public view {
        // 3000 × 1.2345 = 3703.5 → 3704
        assertEq(h.fee(BASE, 1.2345e18, CAP, 0, 1e6), 3704);
        // 3000 × (1 + 1e-18) = 3000.000…003 → 3001
        assertEq(h.fee(BASE, WAD + 1, CAP, 0, 1e6), 3001);
        // 1 × 0.5 = 0.5 → 1
        assertEq(h.fee(1, 0.5e18, CAP, 0, 1e6), 1);
        // exact products unchanged
        assertEq(h.fee(BASE, 1.5e18, CAP, 0, 1e6), 4500);
        assertEq(h.fee(7, 2e18, CAP, 0, 1e6), 14);
        // tiny m on a tiny base: 1 × 1e-18 → 1 (ceil), 0 × anything → 0
        assertEq(h.fee(1, 1, CAP, 0, 1e6), 1);
        assertEq(h.fee(0, 2e18, CAP, 0, 1e6), 0);
    }

    function test_roundingThenClamp() public view {
        // ⌈6000.0003⌉ = 6001, then clamped to maxFee 6000
        assertEq(h.fee(BASE, 2.0000001e18, 3e18, MIN, MAX), 6000);
        // ⌈2699.7⌉ = 2700 = minFee
        assertEq(h.fee(BASE, 0.8999e18, CAP, MIN, MAX), 2700);
    }

    // ================================================================== owner conditions (B4 review)

    /// @notice m = 1e18 returns exactly the base fee: no rounding up without a remainder.
    function test_oneX_returnsExactlyBaseFee() public view {
        uint24 maxLp = LPFeeLibrary.MAX_LP_FEE;
        uint24[6] memory bases = [uint24(0), 1, 500, 3000, 999_999, maxLp];
        for (uint256 i; i < bases.length; ++i) {
            assertEq(h.fee(bases[i], WAD, CAP, 0, maxLp), bases[i], "wide config");
            assertEq(h.fee(bases[i], WAD, CAP, bases[i], bases[i]), bases[i], "min = base = max");
        }
        assertEq(h.fee(BASE, WAD, CAP, MIN, MAX), BASE, "default config");
    }

    /// @notice An exact product equal to a clamp bound returns that bound; rounding never pushes past the clamp.
    function test_clampBoundaries_exactAndWithRemainder() public view {
        // product == maxFee (3000 × 2.0 = 6000) → maxFee
        assertEq(h.fee(BASE, 2e18, 3e18, MIN, MAX), MAX, "product == maxFee");
        // product == minFee (3000 × 0.9 = 2700) → minFee
        assertEq(h.fee(BASE, 0.9e18, CAP, MIN, MAX), MIN, "product == minFee");
        // just below maxFee with a remainder: 5999.9997 → ceil 6000 ≤ maxFee
        assertEq(h.fee(BASE, 1.9999999e18, CAP, MIN, MAX), MAX, "just below maxFee, ceil lands on maxFee");
        // just above maxFee with a remainder: 6000.0003 → 6001 → clamped to maxFee
        assertEq(h.fee(BASE, 2.0000001e18, 3e18, MIN, MAX), MAX, "just above maxFee");
        // just below minFee with a remainder: 2699.9997 → ceil 2700 = minFee
        assertEq(h.fee(BASE, 0.8999999e18, CAP, MIN, MAX), MIN, "just below minFee");
        // just above minFee with a remainder: 2700.0003 → 2701 (inside, not pushed below or past)
        assertEq(h.fee(BASE, 0.9000001e18, CAP, MIN, MAX), MIN + 1, "just above minFee");
        // one pip below maxFee with a remainder: 5999.0003 → 6000 = maxFee
        assertEq(h.fee(BASE, 1.9996667667e18, CAP, MIN, MAX), MAX, "5999.0003 rounds to maxFee, not past it");
        // exact product one pip below maxFee stays (1000 × 5.999 = 5999): no rounding without a remainder
        assertEq(h.fee(1000, 5.999e18, 6e18, 0, MAX), 5999, "exact 5999 stays 5999");
    }

    // ================================================================== bounds, MAX_LP_FEE, invalid configs

    function test_neverAboveMaxLpFee() public view {
        uint24 maxLp = LPFeeLibrary.MAX_LP_FEE;
        assertEq(h.fee(maxLp, type(uint256).max, type(uint256).max, 0, type(uint24).max), maxLp);
        assertEq(h.fee(600_000, 2e18, CAP, 0, type(uint24).max), maxLp, "1.2e6 capped at MAX_LP_FEE");
        assertEq(h.fee(1, 1e24 + 1, type(uint256).max, 0, type(uint24).max), maxLp, "saturating branch");
        assertEq(h.fee(1, 1e24, type(uint256).max, 0, type(uint24).max), maxLp, "boundary of the saturating branch");
        assertEq(h.fee(0, type(uint256).max, type(uint256).max, 0, type(uint24).max), 0, "zero base fee");
    }

    function test_invalidConfig_stillTotalAndBounded() public view {
        // minFee > maxFee: lo collapses to hi
        assertEq(h.fee(BASE, WAD, CAP, 9000, 5000), 5000);
        assertEq(h.fee(BASE, 0, CAP, 9000, 5000), 5000);
        // minFee above MAX_LP_FEE
        assertEq(h.fee(BASE, WAD, CAP, type(uint24).max, type(uint24).max), LPFeeLibrary.MAX_LP_FEE);
        // baseFee outside [minFee, maxFee] with m = 1x is moved inside (always clamp)
        assertEq(h.fee(10_000, WAD, CAP, MIN, MAX), 6000);
        assertEq(h.fee(1_000, WAD, CAP, MIN, MAX), 2700);
        // zero maxFee
        assertEq(h.fee(BASE, 2e18, CAP, 0, 0), 0);
    }

    function test_failOpenPath_isClampedBaseFee() public view {
        assertEq(h.fee(BASE, WAD, CAP, MIN, MAX), BASE);
        assertEq(h.fee(BASE, WAD, WAD, BASE, BASE), BASE);
    }

    // ================================================================== isValidConfig

    function test_isValidConfig_table() public view {
        uint24 maxLp = LPFeeLibrary.MAX_LP_FEE;
        assertTrue(h.isValidConfig(BASE, MIN, MAX, CAP));
        assertTrue(h.isValidConfig(BASE, BASE, BASE, WAD), "degenerate but valid");
        assertTrue(h.isValidConfig(maxLp, 0, maxLp, 1.5e18), "max LP fee");
        assertFalse(h.isValidConfig(BASE, 3001, MAX, CAP), "minFee > baseFee");
        assertFalse(h.isValidConfig(BASE, MIN, 2999, CAP), "baseFee > maxFee");
        assertFalse(h.isValidConfig(BASE, MIN, maxLp + 1, CAP), "maxFee > MAX_LP_FEE");
        assertFalse(h.isValidConfig(BASE, MIN, MAX, 2e18 + 1), "cap > 2x");
        assertFalse(h.isValidConfig(BASE, MIN, MAX, WAD - 1), "cap < 1x");
    }

    // ================================================================== gas (part of beforeSwap; no separate budget item)

    function test_gas_feeClamp_inline() public {
        (uint24 f, uint256 used) = h.feeGas(BASE, 1.2345e18, CAP, MIN, MAX);
        assertEq(f, 3704);
        (, uint256 usedSat) = h.feeGas(BASE, type(uint256).max, type(uint256).max, MIN, MAX);
        emit log_named_uint("FeeClamp.fee, multiply + ceil + clamp", used);
        emit log_named_uint("FeeClamp.fee, saturating branch", usedSat);
        assertLe(used, 500); // regression guard; no separate budget item (part of beforeSwap)
        assertLe(usedSat, 500);
    }
}
