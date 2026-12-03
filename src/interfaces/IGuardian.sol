// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {GuardianState} from "./CuratedTypes.sol";

/// @title IGuardian — independent emergency switches (ARCHITECTURE §11, BACKLOG F3/F4, Route v1 §5)
/// @notice Holds GUARDIAN_ROLE on the hook, strategy and vault. Four independent flags, each with its own trigger:
///
///  | Flag            | Trigger (off-chain monitor, Route v1 §5)                               | Applied to                    |
///  |-----------------|------------------------------------------------------------------------|-------------------------------|
///  | surchargeMode   | REDUCED: kept share of flagged volume < 75% for 2 weeks                | hook.setMaxMultiplier(1.5x)   |
///  |                 | OFF: kept share < 50%                                                  | hook.setSurchargePaused(true) |
///  | fallbackActive  | flagged 60 s markout < 0 over 2 weeks; kept share < 50%;               | strategy.setFallbackActive    |
///  |                 | oracle age > 2 s sustained                                             |                               |
///  | depositsPaused  | rolling 30-day hedged P&L < 0 for 2 consecutive months                 | vault.setDepositsPaused       |
///  | exitMode        | rolling 90-day hedged P&L < 0 with 95% CI excluding 0                  | strategy.setExitMode (pulls,  |
///  |                 |                                                                        | blocks restore) + deposits    |
///  |                 |                                                                        | paused; withdrawals stay open |
///
///         TIGHTEN (risk-reducing): GUARDIAN_ROLE (the guardian multisig) or MONITOR_ROLE (the monitor bot); `enterExit`
///         GUARDIAN_ROLE only. Each call applies its action to the target contract in the same transaction as the flag
///         change, and records who set the flag (each surcharge step separately; `setBy`). Re-asserting a set flag
///         reverts `Guardian__AlreadySet` for everyone.
///         RELAX (unpause, raise k, deactivate fallback, leave exit): the timelock (DEFAULT_ADMIN_ROLE) always; a
///         GUARDIAN_ROLE holder only when every step being cleared was set by MONITOR_ROLE; MONITOR_ROLE never.
///         Leaving exit mode is timelock only (only GUARDIAN_ROLE enters it). Unauthorized relax:
///         AccessControlUnauthorizedAccount(caller, DEFAULT_ADMIN_ROLE).
///         KEEPERS: GUARDIAN_ROLE may revoke (never grant) KEEPER_ROLE on the strategy and the vault (`revokeKeeper`).
///         Design: design/roles.md, design/changes/F1.md (approved 2026-12-03).
interface IGuardian {
    event SurchargeModeSet(uint8 indexed from, uint8 indexed to, bytes32 reason);
    event FallbackActiveSet(bool active, bytes32 reason);
    event DepositsPausedSet(bool paused, bytes32 reason);
    event ExitModeSet(bool exitMode, bytes32 reason);
    event ReducedMultiplierSet(uint256 reducedMultiplierWad);
    /// @notice `keeper` lost KEEPER_ROLE on the strategy and the vault (guardian multisig; revoke only).
    event KeeperRevoked(address indexed keeper, address indexed by, bytes32 reason);

    error Guardian__InvalidSurchargeMode(uint8 mode);
    error Guardian__InvalidFlag(uint8 flag);
    error Guardian__NotTightening(uint8 from, uint8 to);
    error Guardian__NotRelaxing(uint8 from, uint8 to);
    error Guardian__AlreadySet();
    error Guardian__ParameterOutOfBounds();

    function state() external view returns (GuardianState memory);
    function surchargeMode() external view returns (uint8);
    function fallbackActive() external view returns (bool);
    function depositsPaused() external view returns (bool);
    function exitMode() external view returns (bool);

    /// @notice Multiplier cap applied in SURCHARGE_MODE_REDUCED (default 1.5e18; must be < the hook's normal cap).
    function reducedMultiplierWad() external view returns (uint256);

    /// @notice Who set `flag` (GUARDIAN_FLAG_*): SET_BY_NONE (clear), SET_BY_MONITOR or SET_BY_MULTISIG. The multisig
    ///         may relax a flag only while every step being cleared reads SET_BY_MONITOR. Reverts
    ///         `Guardian__InvalidFlag` for an unknown id.
    function setBy(uint8 flag) external view returns (uint8);

    // ------------------------------------------------------------------ tighten (GUARDIAN_ROLE or MONITOR_ROLE; enterExit GUARDIAN_ROLE)
    /// @notice Only to a stricter mode: NORMAL → REDUCED → OFF.
    function tightenSurcharge(uint8 mode, bytes32 reason) external;
    function activateFallback(bytes32 reason) external;
    function pauseDeposits(bytes32 reason) external;
    /// @notice GUARDIAN_ROLE only (never MONITOR_ROLE). Sets exitMode, pauses deposits, and makes the strategy pull and
    ///         stay pulled. Withdrawals stay open.
    function enterExit(bytes32 reason) external;

    /// @notice GUARDIAN_ROLE only (never MONITOR_ROLE). Revokes KEEPER_ROLE from `keeper` on the strategy and the vault
    ///         at once, without the timelock. Revoke only: granting KEEPER_ROLE is timelock-only and no Guardian
    ///         function grants any role.
    function revokeKeeper(address keeper, bytes32 reason) external;

    // ------------------------------------------------------------------ relax (timelock; GUARDIAN_ROLE for monitor-set steps)
    /// @notice Only to a looser mode: OFF → REDUCED → NORMAL. GUARDIAN_ROLE only if every step cleared is monitor-set.
    function relaxSurcharge(uint8 mode, bytes32 reason) external;
    function deactivateFallback(bytes32 reason) external;
    function unpauseDeposits(bytes32 reason) external;
    /// @notice Timelock only.
    function leaveExit(bytes32 reason) external;
    /// @notice Timelock only.
    function setReducedMultiplier(uint256 reducedMultiplierWad_) external;
}
