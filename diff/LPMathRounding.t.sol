// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {LPMath} from "../src/libraries/LPMath.sol";

/// @notice LPMath rounding direction (design/review_checklist.md §2 Maths) against exact references through `vm.ffi`
///         (Python `Decimal` at 80 digits; `Fraction` for the raw layer): amounts, values and liquidityFromValue
///         never exceed the exact value; Δ, |Γ| and |cash gamma| are never below it. `diff` profile only.
contract LPMathRoundingTest is Test {
    string internal python;

    function setUp() public {
        python = vm.envOr("PYTHON", string("python3"));
    }

    /// @dev liquidityFromValue sizes deposits, so it must never exceed ⌊exact L⌋. Its denominator D (recomputed here
    ///      as in LPMath) exceeds the exact one by < 5 wei (2⌈√P⌉ < 2, ⌊√Pa⌋ < 1, ⌊P/⌈√Pb⌉⌋ < 1 + P/Pb), so the
    ///      shortfall is < L · 5 / D + 1 wei.
    function testFuzz_liquidityFromValue_roundsDown(uint256 v, uint256 pa, uint256 widthBps, uint256 p) public {
        pa = bound(pa, 100e18, 100_000e18);
        uint256 pb = pa + pa * bound(widthBps, 1, 100_000) / 10_000;
        p = bound(p, pa + 1, pb - 1);
        v = bound(v, 1e18, 1e30);

        string[] memory cmd = new string[](8);
        (cmd[0], cmd[1], cmd[2], cmd[3]) = (python, "-I", "test/reference/lp_math_ffi.py", "liquidity_exact");
        (cmd[4], cmd[5], cmd[6], cmd[7]) = (vm.toString(v), vm.toString(p), vm.toString(pa), vm.toString(pb));
        uint256 exactFloor = abi.decode(vm.ffi(cmd), (uint256));

        uint256 l = LPMath.liquidityFromValue(v, p, pa, pb);
        assertLe(l, exactFloor, "rounds down");
        uint256 d = 2 * Math.sqrt(p * 1e18, Math.Rounding.Ceil)
            - (Math.sqrt(pa * 1e18) + Math.mulDiv(p, 1e18, Math.sqrt(pb * 1e18, Math.Rounding.Ceil)));
        assertGe(l + Math.mulDiv(exactFloor, 5, d) + 1, exactFloor, "short by < L * 5 / D");
    }

    function _exact(string memory mode, string[] memory args) internal returns (uint256[] memory) {
        string[] memory cmd = new string[](4 + args.length);
        (cmd[0], cmd[1], cmd[2], cmd[3]) = (python, "-I", "test/reference/lp_math_ffi.py", mode);
        for (uint256 i; i < args.length; ++i) {
            cmd[4 + i] = args[i];
        }
        bytes memory raw = vm.ffi(cmd);
        return abi.decode(bytes.concat(abi.encode(uint256(32), raw.length / 32), raw), (uint256[]));
    }

    function _abs(int256 v) internal pure returns (uint256) {
        return v < 0 ? uint256(-v) : uint256(v);
    }

    /// @dev WAD layer: amounts/value/xMax ≤ ⌊exact⌋, Δ/|Γ|/|cash gamma| ≥ ⌈exact⌉ (and close: 1e-12 relative + a few
    ///      wei; value also + 3·P/1e18 wei for the floor on x).
    function testFuzz_rounding_wadLayer(uint256 l, uint256 pa, uint256 widthBps, uint256 p) public {
        l = bound(l, 1e15, 1e30);
        pa = bound(pa, 100e18, 100_000e18);
        uint256 pb = pa + pa * bound(widthBps, 1, 100_000) / 10_000;
        p = bound(p, pa / 2, pb * 2);

        string[] memory args = new string[](4);
        (args[0], args[1], args[2], args[3]) = (vm.toString(l), vm.toString(p), vm.toString(pa), vm.toString(pb));
        uint256[] memory e = _exact("single_exact", args);

        (uint256 x, uint256 y) = LPMath.amounts(l, p, pa, pb);
        uint256[7] memory got = [
            x,
            y,
            LPMath.value(l, p, pa, pb),
            LPMath.xMax(l, pa, pb),
            LPMath.delta(l, p, pa, pb),
            _abs(LPMath.gamma(l, p, pa, pb)),
            _abs(LPMath.cashGamma(l, p, pa, pb))
        ];
        string[7] memory name = ["x", "y", "value", "xMax", "delta", "|gamma|", "|cashGamma|"];
        for (uint256 k; k < 7; ++k) {
            if (k < 4) assertLe(got[k], e[k], string.concat(name[k], " rounds down"));
            else assertGe(got[k], e[k], string.concat(name[k], " rounds toward the larger magnitude"));
            // value = x·P + y: a 1-wei floor on x costs up to P/1e18 wei of value.
            uint256 slack = k == 2 ? 3 * p / 1e18 + 4 : 4;
            assertApproxEqAbs(got[k], e[k], e[k] / 1e12 + slack, string.concat(name[k], " close to exact"));
        }
    }

    /// @dev Raw layer, in range: deltaRaw, |gammaRaw|, |cashGammaRaw| ≥ ⌈exact⌉ (exact rationals in sqrtPriceX96).
    function testFuzz_rounding_rawGreeks(int24 tl, uint24 width, uint24 off, uint128 lraw) public {
        tl = int24(bound(tl, -276_000, -161_000));
        int24 tu = tl + int24(uint24(bound(width, 2, 20_000)));
        int24 t = tl + 1 + int24(uint24(bound(off, 0, uint24(tu - tl - 2))));
        lraw = uint128(bound(lraw, 1e12, 1e27));
        uint160 s = TickMath.getSqrtPriceAtTick(t);
        uint160 sb = TickMath.getSqrtPriceAtTick(tu);

        string[] memory args = new string[](3);
        (args[0], args[1], args[2]) = (vm.toString(s), vm.toString(sb), vm.toString(lraw));
        uint256[] memory e = _exact("raw_greeks_exact", args);

        uint256 d = LPMath.deltaRaw(s, tl, tu, lraw);
        uint256 g = _abs(LPMath.gammaRaw(s, tl, tu, lraw));
        uint256 cg = _abs(LPMath.cashGammaRaw(s, tl, tu, lraw));
        assertGe(d, e[0], "deltaRaw rounds up");
        assertGe(g, e[1], "|gammaRaw| rounds up");
        assertGe(cg, e[2], "|cashGammaRaw| rounds up");
        assertApproxEqAbs(d, e[0], e[0] / 1e12 + 2, "deltaRaw close");
        assertApproxEqAbs(g, e[1], e[1] / 1e12 + 4, "gammaRaw close");
        assertApproxEqAbs(cg, e[2], 1, "cashGammaRaw exact up to the ceiling");
    }

    /// @dev lvrRate is a cost: never below ⌈exact⌉, and close (1e-9 relative + 4 wei).
    function testFuzz_rounding_lvrRateUp(uint256 sigma, uint256 l, uint256 p) public {
        sigma = bound(sigma, 0.01e18, 3e18);
        l = bound(l, 1e15, 1e30);
        p = bound(p, 1e18, 1e24);
        string[] memory args = new string[](3);
        (args[0], args[1], args[2]) = (vm.toString(sigma), vm.toString(l), vm.toString(p));
        uint256 exactCeil = _exact("lvr_exact", args)[0];
        uint256 got = LPMath.lvrRate(sigma, l, p);
        assertGe(got, exactCeil, "lvrRate rounds up");
        // Each intermediate (σ², σ²·L) is rounded up by < 1 wei; small σ and L make that up to ~1e-11 relative.
        assertApproxEqAbs(got, exactCeil, exactCeil / 1e9 + 4, "lvrRate close to exact");
    }
}
