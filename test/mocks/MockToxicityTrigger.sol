// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {OracleState, WAD} from "../../src/interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {FailureModes} from "./FailureModes.sol";

/// @notice Returns a settable multiplier, optionally only for one swap direction; honours FailureModes.
contract MockToxicityTrigger is IToxicityTrigger, FailureModes {
    uint256 public multiplierWad = WAD;
    /// @dev 0 = apply to both directions; 1 = only zeroForOne swaps; 2 = only oneForZero swaps.
    uint8 public directionFilter;

    function setMultiplier(uint256 m) external {
        multiplierWad = m;
    }

    function setDirectionFilter(uint8 f) external {
        directionFilter = f;
    }

    function multiplier(bool zeroForOne, int256, uint160, OracleState calldata) external view returns (uint256 m) {
        m = multiplierWad;
        if ((directionFilter == 1 && !zeroForOne) || (directionFilter == 2 && zeroForOne)) m = WAD;
        _applyFailure(abi.encode(m));
    }
}
