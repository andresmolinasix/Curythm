// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

/// @notice T0.2: test/fixtures/vectors.json (README §12) loads from Solidity and carries the values C1 must match.
contract VectorsFixtureTest is Test {
    string internal json;

    function setUp() public {
        json = vm.readFile("test/fixtures/vectors.json");
    }

    function test_singlePositionVectorsLoad() public view {
        int256 x = vm.parseInt(vm.parseJsonString(json, ".single.expected.x.referenceWad"));
        int256 gamma = vm.parseInt(vm.parseJsonString(json, ".single.expected.gamma.referenceWad"));
        assertApproxEqRel(x, 1.35433e18, 0.001e18, "x within 0.1% of README");
        assertApproxEqRel(gamma, -0.0030429e18, 0.001e18, "gamma within 0.1% of README");
    }

    function test_bookAndRebalancingVectorsLoad() public view {
        int256 deltaBook = vm.parseInt(vm.parseJsonString(json, ".book.expected.deltaBook.referenceWad"));
        assertApproxEqRel(deltaBook, 3.447e18, 0.001e18);
        int256 t4 = vm.parseInt(vm.parseJsonString(json, ".rebalancing.steps[4].bookDelta.referenceWad"));
        assertApproxEqRel(t4, 6.734e18, 0.001e18);
    }
}
