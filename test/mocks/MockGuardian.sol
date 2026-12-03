// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {GuardianState, SURCHARGE_MODE_NORMAL, SURCHARGE_MODE_OFF} from "../../src/interfaces/CuratedTypes.sol";
import {IGuardian} from "../../src/interfaces/IGuardian.sol";

/// @notice The four independent flags with the interface's direction rules. No roles and no target contracts:
///         Lane F (F3/F4) wires the real guardian to the hook, strategy and vault.
contract MockGuardian is IGuardian {
    GuardianState internal _s;
    uint256 public reducedMultiplierWad = 1.5e18;

    function state() external view returns (GuardianState memory) {
        return _s;
    }

    function surchargeMode() external view returns (uint8) {
        return _s.surchargeMode;
    }

    function fallbackActive() external view returns (bool) {
        return _s.fallbackActive;
    }

    function depositsPaused() external view returns (bool) {
        return _s.depositsPaused;
    }

    function exitMode() external view returns (bool) {
        return _s.exitMode;
    }

    // ------------------------------------------------------------------ tighten
    function tightenSurcharge(uint8 mode, bytes32 reason) external {
        if (mode > SURCHARGE_MODE_OFF) revert Guardian__InvalidSurchargeMode(mode);
        if (mode <= _s.surchargeMode) revert Guardian__NotTightening(_s.surchargeMode, mode);
        emit SurchargeModeSet(_s.surchargeMode, mode, reason);
        _s.surchargeMode = mode;
    }

    function activateFallback(bytes32 reason) external {
        if (_s.fallbackActive) revert Guardian__AlreadySet();
        _s.fallbackActive = true;
        emit FallbackActiveSet(true, reason);
    }

    function pauseDeposits(bytes32 reason) external {
        if (_s.depositsPaused) revert Guardian__AlreadySet();
        _s.depositsPaused = true;
        emit DepositsPausedSet(true, reason);
    }

    function enterExit(bytes32 reason) external {
        if (_s.exitMode) revert Guardian__AlreadySet();
        _s.exitMode = true;
        emit ExitModeSet(true, reason);
        if (!_s.depositsPaused) {
            _s.depositsPaused = true;
            emit DepositsPausedSet(true, reason);
        }
    }

    // ------------------------------------------------------------------ relax
    function relaxSurcharge(uint8 mode, bytes32 reason) external {
        if (mode >= _s.surchargeMode) revert Guardian__NotRelaxing(_s.surchargeMode, mode);
        emit SurchargeModeSet(_s.surchargeMode, mode, reason);
        _s.surchargeMode = mode;
    }

    function deactivateFallback(bytes32 reason) external {
        if (!_s.fallbackActive) revert Guardian__AlreadySet();
        _s.fallbackActive = false;
        emit FallbackActiveSet(false, reason);
    }

    function unpauseDeposits(bytes32 reason) external {
        if (!_s.depositsPaused) revert Guardian__AlreadySet();
        _s.depositsPaused = false;
        emit DepositsPausedSet(false, reason);
    }

    function leaveExit(bytes32 reason) external {
        if (!_s.exitMode) revert Guardian__AlreadySet();
        _s.exitMode = false;
        emit ExitModeSet(false, reason);
    }

    function setReducedMultiplier(uint256 m) external {
        if (m == 0) revert Guardian__ParameterOutOfBounds();
        reducedMultiplierWad = m;
        emit ReducedMultiplierSet(m);
    }

    /// @dev Silence the unused-import lint for SURCHARGE_MODE_NORMAL (documented default).
    function normalMode() external pure returns (uint8) {
        return SURCHARGE_MODE_NORMAL;
    }

    // ------------------------------------------------------------------ provenance and keepers (F1, design/changes/F1.md)
    /// @dev The mock tracks no provenance: every valid flag reports SET_BY_NONE (0). Lane F's Guardian implements it.
    function setBy(uint8 flag) external pure returns (uint8) {
        if (flag == 0 || flag > 5) revert Guardian__InvalidFlag(flag);
        return 0;
    }

    /// @dev No targets wired in the mock: only the event.
    function revokeKeeper(address keeper, bytes32 reason) external {
        emit KeeperRevoked(keeper, msg.sender, reason);
    }
}
