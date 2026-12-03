// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {LPMath} from "../../src/libraries/LPMath.sol";

/// @notice C1 acceptance: every value in test/fixtures/vectors.json (README §12) within 0.1% of its `reference`
///         (`hedgeTradeEth` carries `value`, compared the same way). Pure Solidity, default profile.
contract LPMathVectorsTest is Test {
    uint256 internal constant TOL = 0.001e18; // 0.1%
    uint256 internal constant DAYS_PER_YEAR = 365;

    string internal json;

    function setUp() public {
        json = vm.readFile("test/fixtures/vectors.json");
    }

    // ------------------------------------------------------------------------------------------ fixture I/O

    function _in(string memory key) internal view returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, string.concat(key, ".wad")));
    }

    function _ref(string memory key) internal view returns (int256) {
        return vm.parseInt(vm.parseJsonString(json, string.concat(key, ".referenceWad")));
    }

    function _check(int256 actual, string memory key) internal view {
        assertApproxEqRel(actual, _ref(key), TOL, key);
    }

    function _check(uint256 actual, string memory key) internal view {
        _check(int256(actual), key);
    }

    function _idx(string memory base, uint256 i, string memory tail) internal pure returns (string memory) {
        return string.concat(base, "[", vm.toString(i), "]", tail);
    }

    // ----------------------------------------------------------------------------------------------- single

    function test_vectors_single() public view {
        uint256 l = _in(".single.inputs.L");
        uint256 pa = _in(".single.inputs.Pa");
        uint256 pb = _in(".single.inputs.Pb");
        uint256 p = _in(".single.inputs.P");

        (uint256 x, uint256 y) = LPMath.amounts(l, p, pa, pb);
        _check(x, ".single.expected.x");
        _check(y, ".single.expected.y");
        _check(LPMath.value(l, p, pa, pb), ".single.expected.value");
        _check(LPMath.gamma(l, p, pa, pb), ".single.expected.gamma");
        _check(LPMath.cashGamma(l, p, pa, pb), ".single.expected.cashGamma");
        _check(LPMath.xMax(l, pa, pb), ".single.expected.xMax");
        _check(LPMath.lvrRate(_in(".single.inputs.sigma"), l, p), ".single.expected.lvrPerYear");
        _check(
            LPMath.stripBucketWeightSingle(l, _in(".single.inputs.stripLo"), _in(".single.inputs.stripHi")),
            ".single.expected.stripBucket"
        );
    }

    // ------------------------------------------------------------------------------------------------- book

    function _bookPositions() internal view returns (LPMath.RangeWad[] memory ps) {
        ps = new LPMath.RangeWad[](3);
        for (uint256 i; i < 3; ++i) {
            ps[i] = LPMath.RangeWad({
                liquidity: _in(_idx(".book.inputs.positions", i, ".L")),
                priceLower: _in(_idx(".book.inputs.positions", i, ".Pa")),
                priceUpper: _in(_idx(".book.inputs.positions", i, ".Pb"))
            });
        }
    }

    function test_vectors_book() public view {
        LPMath.RangeWad[] memory ps = _bookPositions();
        uint256 p = _in(".book.inputs.P");

        _check(LPMath.lActive(ps, p), ".book.expected.lActive");
        _check(LPMath.gammaBook(ps, p), ".book.expected.gammaBook");
        _check(LPMath.deltaBook(ps, p), ".book.expected.deltaBook");
        for (uint256 i; i < 3; ++i) {
            _check(
                LPMath.delta(ps[i].liquidity, p, ps[i].priceLower, ps[i].priceUpper),
                _idx(".book.expected.deltaByPosition", i, "")
            );
        }
    }

    function test_vectors_bookStrip() public view {
        LPMath.RangeWad[] memory ps = _bookPositions();
        uint256[] memory edges = new uint256[](6);
        for (uint256 i; i < 6; ++i) {
            edges[i] = _in(_idx(".book.inputs.stripEdges", i, ""));
        }
        uint256[] memory w = LPMath.stripBucketWeights(ps, edges);
        assertEq(w.length, 5);
        uint256 total;
        for (uint256 k; k < 5; ++k) {
            _check(w[k], _idx(".book.expected.stripBuckets", k, ""));
            total += w[k];
        }
        _check(total, ".book.expected.stripTotal");
    }

    // ----------------------------------------------------------------------------------------------- market

    function test_vectors_market() public view {
        uint256 v0 = _in(".market.inputs.capitalUsdc");
        uint256 p = _in(".market.inputs.P");
        uint256 pa = _in(".market.inputs.Pa");
        uint256 pb = _in(".market.inputs.Pb");
        uint256 apr = _in(".market.inputs.poolFeeApr");

        uint256 l = LPMath.liquidityFromValue(v0, p, pa, pb);
        _check(l, ".market.expected.L");
        (uint256 x, uint256 y) = LPMath.amounts(l, p, pa, pb);
        _check(x, ".market.expected.x");
        _check(y, ".market.expected.y");
        _check(LPMath.gamma(l, p, pa, pb), ".market.expected.gamma");

        uint256 feesPerYear = v0 * apr / 1e18;
        _check(feesPerYear / DAYS_PER_YEAR, ".market.expected.feesPerDay");
        _check(LPMath.lvrRate(_in(".market.inputs.sigma"), l, p) / DAYS_PER_YEAR, ".market.expected.lvrPerDay");
        _check(LPMath.sigmaFee(feesPerYear, l, p), ".market.expected.sigmaFee");

        // The deposit is worth its capital at the join price.
        assertApproxEqRel(LPMath.value(l, p, pa, pb), v0, 1e9, "value == capital");
    }

    // ------------------------------------------------------------------------------------------ rebalancing

    function _rebalPosition(string memory name) internal view returns (LPMath.RangeWad memory r) {
        for (uint256 i; i < 4; ++i) {
            string memory base = _idx(".rebalancing.inputs.positions", i, "");
            if (keccak256(bytes(vm.parseJsonString(json, string.concat(base, ".name")))) != keccak256(bytes(name))) {
                continue;
            }
            uint256 pa = _in(string.concat(base, ".Pa"));
            uint256 pb = _in(string.concat(base, ".Pb"));
            uint256 l = LPMath.liquidityFromValue(
                _in(string.concat(base, ".capitalUsdc")), _in(string.concat(base, ".joinPrice")), pa, pb
            );
            return LPMath.RangeWad({liquidity: l, priceLower: pa, priceUpper: pb});
        }
        revert(string.concat("unknown position ", name));
    }

    /// @dev bookDelta per step from LPMath; hedgeTradeEth applies the fixture's band rule (C3 owns the real logic):
    ///      trade = gap when |bookDelta − hedge| > band, and the hedge then moves to bookDelta.
    function test_vectors_rebalancing() public view {
        int256 band = int256(_in(".rebalancing.inputs.bandEth"));
        int256 hedge;
        for (uint256 s; s < 5; ++s) {
            string memory step = _idx(".rebalancing.steps", s, "");
            string[] memory names = vm.parseJsonStringArray(json, string.concat(step, ".positions"));
            LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](names.length);
            for (uint256 i; i < names.length; ++i) {
                ps[i] = _rebalPosition(names[i]);
            }
            int256 d = int256(LPMath.deltaBook(ps, _in(string.concat(step, ".P"))));
            _check(d, string.concat(step, ".bookDelta"));

            int256 gap = d - hedge;
            int256 trade;
            if (gap > band || gap < -band) {
                trade = gap;
                hedge = d;
            }
            int256 expectedTrade = vm.parseInt(vm.parseJsonString(json, string.concat(step, ".hedgeTradeEth.wad")));
            assertApproxEqRel(trade, expectedTrade, TOL, string.concat(step, ".hedgeTradeEth"));
        }
    }
}
