// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

/// @title StrategyManager size budget (design/changes/E2-size.md, option A)
/// @notice EIP-170 caps runtime code at 24,576 B. The budget is 23,500 B (≈ 1 KB margin). Feature code that would
///         exceed it goes into a feature library (StrategyState storage), not into StrategyManager.
/// @dev Named `test_gas_*` so the coverage run (unoptimized, larger bytecode) skips it, like the gas-number tests.
///      Reads the optimized artifact of the current build profile (default and ci profiles both optimize).
contract StrategyManagerSizeTest is Test {
    uint256 internal constant EIP170_LIMIT = 24_576;
    uint256 internal constant SIZE_BUDGET = 23_500;

    function test_gas_size_strategyManagerRuntimeWithinBudget() public view {
        uint256 size = vm.getDeployedCode("StrategyManager.sol:StrategyManager").length;
        assertLe(size, SIZE_BUDGET, "StrategyManager runtime over the 23,500 B budget");
        assertLe(SIZE_BUDGET, EIP170_LIMIT);
    }
}
