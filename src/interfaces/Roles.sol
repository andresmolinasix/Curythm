// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title Roles — AccessControl role ids shared by every contract (ARCHITECTURE §11; matrix in design/roles.md, F1)
/// @notice DEFAULT_ADMIN_ROLE (0x00) is held by the TimelockController: parameters, de-escalation, role grants.
library Roles {
    /// @notice Risk-reducing actions only (pause surcharge, lower k, activate fallback, pause deposits, escalate).
    bytes32 internal constant GUARDIAN_ROLE = keccak256("CURATED_GUARDIAN_ROLE");
    /// @notice Range keeper, hedge keeper (queue processing), fallback pull/restore.
    bytes32 internal constant KEEPER_ROLE = keccak256("CURATED_KEEPER_ROLE");
    /// @notice Off-chain monitor: kill-state escalation from the Route v1 §5 criteria.
    bytes32 internal constant MONITOR_ROLE = keccak256("CURATED_MONITOR_ROLE");
    /// @notice N-of-M oracle updaters (signers; updates are relayed permissionlessly).
    bytes32 internal constant ORACLE_SIGNER_ROLE = keccak256("CURATED_ORACLE_SIGNER_ROLE");
    /// @notice Hedge keeper's report-signing key.
    bytes32 internal constant HEDGE_REPORTER_ROLE = keccak256("CURATED_HEDGE_REPORTER_ROLE");
}
