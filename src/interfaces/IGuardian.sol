// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title IGuardian — risk-reducing emergency actions and the kill-switch state machine (ARCHITECTURE §11, F3/F4)
/// @notice Holds GUARDIAN_ROLE on the hook, strategy and vault and exposes ONLY risk-reducing actions: pause the
///         surcharge, lower k, activate fallback, pause deposits, escalate the kill state. Reversals (unpause, raise k,
///         deactivate fallback, de-escalate) go through the timelock.
///
///         Kill states (KILL_* in CuratedTypes), ordered by severity; each level applies its own action and keeps the
///         actions of the levels below it:
///           NORMAL → K_REDUCED (max multiplier 1.5x) → SURCHARGE_OFF_FALLBACK (surcharge paused + fallback active)
///           → DEPOSITS_PAUSED → EXIT (liquidity pulled, deposits paused; withdrawals stay open).
///         `escalate` only moves up (GUARDIAN_ROLE or MONITOR_ROLE — the off-chain monitor applies the Route v1 §5
///         kill criteria); `deescalate` only moves down (timelock).
interface IGuardian {
    event KillStateChanged(uint8 indexed from, uint8 indexed to, bytes32 reason);
    event SurchargePaused(bytes32 reason);
    event MultiplierLowered(uint256 maxMultiplierWad, bytes32 reason);
    event FallbackActivated(bytes32 reason);
    event DepositsPaused(bytes32 reason);

    error Guardian__NotRiskReducing(uint8 from, uint8 to);
    error Guardian__NotDeescalation(uint8 from, uint8 to);
    error Guardian__InvalidState(uint8 state);
    error Guardian__MultiplierNotLower(uint256 current, uint256 requested);

    function killState() external view returns (uint8);

    // ------------------------------------------------------------------ risk-reducing (GUARDIAN_ROLE; escalate also MONITOR_ROLE)
    function escalate(uint8 to, bytes32 reason) external;
    function pauseSurcharge(bytes32 reason) external;
    function lowerMultiplier(uint256 maxMultiplierWad, bytes32 reason) external;
    function activateFallback(bytes32 reason) external;
    function pauseDeposits(bytes32 reason) external;

    // ------------------------------------------------------------------ timelock only
    function deescalate(uint8 to, bytes32 reason) external;
}
