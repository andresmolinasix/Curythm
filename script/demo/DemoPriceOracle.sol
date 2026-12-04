// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PriceOracle} from "../../src/PriceOracle.sol";

/// @title DemoPriceOracle — DEMO ONLY: the real PriceOracle plus a `heldSince()` that always returns 0
/// @notice StrategyManager (E1) reads `heldSince()` for A4's held-update guard, which PriceOracle gains only with A4.
///         Until then the demo uses this subclass: the 2-of-3 signatures, change bound, age checks and every other
///         rule are the real contract's; only the held-update state is absent (never held). Same stand-in as the
///         `vm.mockCall` in test/e2e/Lifecycle.t.sol. Replace with the A4 PriceOracle when it merges.
contract DemoPriceOracle is PriceOracle {
    constructor(address admin, address[] memory signers, uint256 quorum) PriceOracle(admin, signers, quorum) {}

    function heldSince() external pure returns (uint256) {
        return 0;
    }
}
