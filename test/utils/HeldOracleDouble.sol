// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";

/// @title HeldOracleDouble — MockPriceOracle plus the A4 `heldSince()` view (E1)
/// @notice Local test double until A4 re-tags `IPriceOracle` with `heldSince()` and the integrator adds it to
///         `MockPriceOracle` (design/changes/A4-held-update.md). `heldSince` != 0 means the oracle is holding a
///         bound-rejected update.
contract HeldOracleDouble is MockPriceOracle {
    uint256 public heldSince;

    function setHeldSince(uint256 timestamp) external {
        heldSince = timestamp;
    }
}
