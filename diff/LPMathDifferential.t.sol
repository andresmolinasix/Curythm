// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {LPMath} from "../src/libraries/LPMath.sol";

/// @notice C1 differential fuzz: LPMath vs test/reference/lp_math.py through `vm.ffi`.
/// @dev Lives in diff/, the test folder of the `diff` profile (ffi on): `FOUNDRY_PROFILE=diff forge test`. Other
///      profiles never compile it. The interpreter comes from $PYTHON (default `python3`).
///      Tolerance: |solidity − python| ≤ scale · 1e-9 + a few wei, where `scale` is the magnitude the value is a
///      difference of (e.g. L/√Pa for ETH amounts), because the float reference loses relative precision when
///      1/√P − 1/√Pb cancels near a bound. Prices are multiples of 1e9 wei so that distinct prices stay distinct and
///      ordered after the float conversion (range-membership tests agree on both sides).
contract LPMathDifferentialTest is Test {
    uint256 internal constant REL = 1e9; // 1e-9 · scale (scale in WAD)
    uint256 internal constant PRICE_QUANTUM = 1e9;

    string internal python;

    function setUp() public {
        python = vm.envOr("PYTHON", string("python3"));
    }

    // ------------------------------------------------------------------------------------------------ ffi

    function _py(string memory mode, string[] memory args) internal returns (int256[] memory) {
        string[] memory cmd = new string[](4 + args.length);
        (cmd[0], cmd[1], cmd[2], cmd[3]) = (python, "-I", "test/reference/lp_math_ffi.py", mode);
        for (uint256 i; i < args.length; ++i) {
            cmd[4 + i] = args[i];
        }
        bytes memory raw = vm.ffi(cmd);
        // The script prints N static int256 words; prefix offset and length to decode them as int256[].
        return abi.decode(bytes.concat(abi.encode(uint256(32), raw.length / 32), raw), (int256[]));
    }

    function _s(uint256 v) internal pure returns (string memory) {
        return vm.toString(v);
    }

    function _close(int256 actual, int256 expected, uint256 scale, uint256 absWei, string memory what) internal pure {
        assertApproxEqAbs(actual, expected, scale / REL + absWei, what);
    }

    function _closeRel(int256 actual, int256 expected, string memory what) internal pure {
        assertApproxEqAbs(actual, expected, _abs(expected) / REL + 2, what);
    }

    function _abs(int256 v) internal pure returns (uint256) {
        return v < 0 ? uint256(-v) : uint256(v);
    }

    // ------------------------------------------------------------------------------------------- generators

    /// @dev Log-uniform-ish value in [10^lo, 10^(hi+1)).
    function _logBound(uint256 seed, uint256 lo, uint256 hi) internal pure returns (uint256) {
        uint256 e = bound(seed % 256, lo, hi);
        return bound(seed >> 8, 10 ** e, 10 ** (e + 1) - 1);
    }

    function _price(uint256 seed, uint256 lo, uint256 hi) internal pure returns (uint256) {
        return bound(seed, lo, hi) / PRICE_QUANTUM * PRICE_QUANTUM;
    }

    function _range(uint256 seedA, uint256 seedW) internal pure returns (uint256 pa, uint256 pb) {
        pa = _price(seedA, 100e18, 100_000e18);
        pb = (pa + pa * bound(seedW, 10, 100_000) / 10_000) / PRICE_QUANTUM * PRICE_QUANTUM; // 0.1% .. 10x
    }

    // ---------------------------------------------------------------------------------------------- tests

    function testFuzz_diff_single(uint256 lSeed, uint256 paSeed, uint256 wSeed, uint256 pSeed, uint256 sigma) public {
        uint256 l = _logBound(lSeed, 15, 29);
        (uint256 pa, uint256 pb) = _range(paSeed, wSeed);
        uint256 p = _price(pSeed, pa / 2, pb * 2);
        sigma = bound(sigma, 0.01e18, 3e18);

        string[] memory args = new string[](5);
        (args[0], args[1], args[2], args[3], args[4]) = (_s(l), _s(p), _s(pa), _s(pb), _s(sigma));
        int256[] memory r = _py("single", args);

        uint256 ethScale = l * 1e18 / LPMath.sqrtWad(pa); // L/√Pa
        uint256 usdcScale = l * LPMath.sqrtWad(pb) / 1e18; // L·√Pb
        (uint256 x, uint256 y) = LPMath.amounts(l, p, pa, pb);
        _close(int256(x), r[0], ethScale, 4, "x");
        _close(int256(y), r[1], usdcScale, 4, "y");
        _close(int256(LPMath.value(l, p, pa, pb)), r[2], ethScale * p / 1e18 + usdcScale, 8, "value");
        _close(int256(LPMath.delta(l, p, pa, pb)), r[3], ethScale, 4, "delta");
        _closeRel(LPMath.gamma(l, p, pa, pb), r[4], "gamma");
        _closeRel(LPMath.cashGamma(l, p, pa, pb), r[5], "cashGamma");
        _close(int256(LPMath.xMax(l, pa, pb)), r[6], ethScale, 4, "xMax");
        _closeRel(int256(LPMath.lvrRate(sigma, l, p)), r[7], "lvrRate");
    }

    function testFuzz_diff_market(uint256 vSeed, uint256 paSeed, uint256 wSeed, uint256 pSeed, uint256 apr) public {
        uint256 v = _logBound(vSeed, 18, 29);
        (uint256 pa, uint256 pb) = _range(paSeed, wSeed);
        uint256 p = _price(pSeed, pa + PRICE_QUANTUM, pb - PRICE_QUANTUM);
        uint256 fees = v * bound(apr, 0.001e18, 5e18) / 1e18;

        string[] memory args = new string[](5);
        (args[0], args[1], args[2], args[3], args[4]) = (_s(v), _s(p), _s(pa), _s(pb), _s(fees));
        int256[] memory r = _py("market", args);

        uint256 l = LPMath.liquidityFromValue(v, p, pa, pb);
        // The float denominator 2√P − √Pa − P/√Pb cancels for narrow ranges: compare L at 1e-7.
        assertApproxEqRel(int256(l), r[0], 1e11, "L");
        _closeRel(int256(LPMath.sigmaFee(fees, uint256(r[0]), p)), r[1], "sigmaFee");
    }

    function testFuzz_diff_book(uint256 seed, uint256 pSeed) public {
        string[] memory args = new string[](14);
        LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](3);
        uint256 ethScale;
        uint256 lScale;
        for (uint256 i; i < 3; ++i) {
            uint256 l = _logBound(uint256(keccak256(abi.encode(seed, i, "L"))), 15, 27);
            (uint256 pa, uint256 pb) = _range(
                _price(uint256(keccak256(abi.encode(seed, i, "Pa"))), 1000e18, 5000e18),
                uint256(keccak256(abi.encode(seed, i, "W")))
            );
            ps[i] = LPMath.RangeWad(l, pa, pb);
            (args[1 + 3 * i], args[2 + 3 * i], args[3 + 3 * i]) = (_s(l), _s(pa), _s(pb));
            ethScale += l * 1e18 / LPMath.sqrtWad(pa);
            lScale += l;
        }
        uint256 p = _price(pSeed, 500e18, 60_000e18);
        args[0] = _s(p);
        uint256[] memory edges = new uint256[](4);
        edges[0] = _price(uint256(keccak256(abi.encode(seed, "E0"))), 500e18, 3000e18);
        for (uint256 k = 1; k < 4; ++k) {
            edges[k] = _price(uint256(keccak256(abi.encode(seed, "E", k))), edges[k - 1] + PRICE_QUANTUM, 60_000e18);
        }
        (args[10], args[11], args[12], args[13]) = (_s(edges[0]), _s(edges[1]), _s(edges[2]), _s(edges[3]));

        int256[] memory r = _py("book", args);
        // The reference sums the liquidityNet map in floats, so exited positions leave a residual ~1e-16 · ΣL.
        _close(int256(LPMath.lActive(ps, p)), r[0], lScale, 2, "lActive");
        _close(int256(LPMath.deltaBook(ps, p)), r[1], ethScale, 12, "deltaBook");
        _close(LPMath.gammaBook(ps, p), r[2], _abs(LPMath.gammaUnbounded(lScale, p)), 2, "gammaBook");
        uint256[] memory w = LPMath.stripBucketWeights(ps, edges);
        for (uint256 k; k < 3; ++k) {
            _close(int256(w[k]), r[3 + k], ethScale, 12, "bucket");
        }
    }

    function testFuzz_diff_stripSingle(uint256 lSeed, uint256 loSeed, uint256 wSeed) public {
        uint256 l = _logBound(lSeed, 15, 29);
        (uint256 lo, uint256 hi) = _range(loSeed, wSeed);
        string[] memory args = new string[](3);
        (args[0], args[1], args[2]) = (_s(l), _s(lo), _s(hi));
        int256[] memory r = _py("strip", args);
        _close(int256(LPMath.stripBucketWeightSingle(l, lo, hi)), r[0], l * 1e18 / LPMath.sqrtWad(lo), 4, "strip");
    }

    function testFuzz_diff_raw(int24 tl, uint24 width, int24 t, uint128 lraw) public {
        tl = int24(bound(tl, -276_000, -161_000)); // ~1 .. ~100,000 USDC/ETH
        int24 tu = tl + int24(uint24(bound(width, 10, 20_000)));
        t = int24(bound(t, tl - 2000, tu + 2000));
        lraw = uint128(bound(lraw, 1e12, 1e27));
        uint160 s = TickMath.getSqrtPriceAtTick(t);

        string[] memory args = new string[](4);
        (args[0], args[1], args[2], args[3]) = (_s(s), vm.toString(int256(tl)), vm.toString(int256(tu)), _s(lraw));
        int256[] memory r = _py("raw", args);

        uint256 lWad = uint256(lraw) * LPMath.LIQUIDITY_RAW_TO_WAD;
        uint256 pa = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(tl));
        uint256 pb = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(tu));
        (uint256 a0, uint256 a1) = LPMath.amountsRaw(s, tl, tu, lraw);
        _close(int256(a0), r[0], lWad * 1e18 / LPMath.sqrtWad(pa), 2, "amount0");
        _close(int256(a1 * LPMath.USDC_RAW_TO_WAD), r[1], lWad * LPMath.sqrtWad(pb) / 1e18, 2e12, "amount1");
        if (t != tl && t != tu) {
            _closeRel(LPMath.gammaRaw(s, tl, tu, lraw), r[2], "gamma");
            _closeRel(LPMath.cashGammaRaw(s, tl, tu, lraw), r[3], "cashGamma");
        }
    }
}
