// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

/// @title CuratedTimelock — the governance timelock, with its delay bounded in code (F2)
/// @notice The only DEFAULT_ADMIN_ROLE holder on every contract (design/roles.md). OpenZeppelin TimelockController with
///         two changes (owner decisions 2026-12-03, design/timelock.md §2):
///         - `minDelay` stays within [MIN_DELAY, MAX_DELAY] = [48 h, 14 d], at construction and in `updateDelay`.
///           The 48 h floor keeps the delay ≥ maxQueueDelay (≤ 24 h, E5) + 24 h at every allowed setting, so a queued
///           LP can exit before a scheduled change lands. Plain OZ would let a proposal set the delay to 0.
///         - No optional admin: the timelock administers itself from deployment. Cancellers are passed explicitly
///           (the guardian multisig's veto) besides the proposers, which OZ makes cancellers anyway.
///         Roles at deployment: proposers = the governance multisig; executors = the governance multisig only;
///         cancellers = the governance multisig + the guardian multisig.
/// @dev Emergency actions do not wait for this delay: tightening and the multisig's clearing of monitor-set flags and
///      keeper revocation go through the Guardian contract (F1, F3).
contract CuratedTimelock is TimelockController {
    /// @notice Lowest allowed `minDelay`.
    uint256 public constant MIN_DELAY = 48 hours;
    /// @notice Highest allowed `minDelay`.
    uint256 public constant MAX_DELAY = 14 days;

    error CuratedTimelock__DelayOutOfBounds(uint256 delay);

    /// @param minDelay Initial delay, in [MIN_DELAY, MAX_DELAY].
    /// @param proposers Get PROPOSER_ROLE and CANCELLER_ROLE (the governance multisig).
    /// @param executors Get EXECUTOR_ROLE (the governance multisig). `address(0)` would open execution to anyone.
    /// @param cancellers Additional CANCELLER_ROLE holders (the guardian multisig).
    constructor(uint256 minDelay, address[] memory proposers, address[] memory executors, address[] memory cancellers)
        TimelockController(minDelay, proposers, executors, address(0))
    {
        _checkDelay(minDelay);
        for (uint256 i; i < cancellers.length; ++i) {
            _grantRole(CANCELLER_ROLE, cancellers[i]);
        }
    }

    /// @inheritdoc TimelockController
    /// @dev Caller first (only the timelock itself, through a delayed operation), then the bounds.
    function updateDelay(uint256 newDelay) public virtual override {
        if (_msgSender() != address(this)) revert TimelockUnauthorizedCaller(_msgSender());
        _checkDelay(newDelay);
        super.updateDelay(newDelay);
    }

    function _checkDelay(uint256 delay) private pure {
        if (delay < MIN_DELAY || delay > MAX_DELAY) revert CuratedTimelock__DelayOutOfBounds(delay);
    }
}
