// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {KILL_EXIT} from "../../src/interfaces/CuratedTypes.sol";
import {IGuardian} from "../../src/interfaces/IGuardian.sol";

/// @notice Kill-state ratchet with the interface's direction rules; actions only emit events (no roles, no targets).
contract MockGuardian is IGuardian {
    uint8 public killState;
    uint256 public maxMultiplierWad = 2e18;

    function escalate(uint8 to, bytes32 reason) external {
        if (to > KILL_EXIT) revert Guardian__InvalidState(to);
        if (to <= killState) revert Guardian__NotRiskReducing(killState, to);
        emit KillStateChanged(killState, to, reason);
        killState = to;
    }

    function deescalate(uint8 to, bytes32 reason) external {
        if (to >= killState) revert Guardian__NotDeescalation(killState, to);
        emit KillStateChanged(killState, to, reason);
        killState = to;
    }

    function pauseSurcharge(bytes32 reason) external {
        emit SurchargePaused(reason);
    }

    function lowerMultiplier(uint256 m, bytes32 reason) external {
        if (m >= maxMultiplierWad) revert Guardian__MultiplierNotLower(maxMultiplierWad, m);
        maxMultiplierWad = m;
        emit MultiplierLowered(m, reason);
    }

    function activateFallback(bytes32 reason) external {
        emit FallbackActivated(reason);
    }

    function pauseDeposits(bytes32 reason) external {
        emit DepositsPaused(reason);
    }
}
