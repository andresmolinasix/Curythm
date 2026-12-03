// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

import {RedeemRequest} from "./CuratedTypes.sol";
import {IStrategyManager} from "./IStrategyManager.sol";

/// @title ICuratedVault — one ERC-4626 vault (asset USDC), Market-neutral class only (ARCHITECTURE §9)
/// @notice
///  - totalAssets() = strategy.totalNav(): LP position + idle tokens at the ORACLE price + hedge equity − accrued
///    costs. USDC set aside for processed-but-unclaimed requests is excluded (it is owed, not NAV).
///  - Deposits: USDC only, synchronous (deposit/mint), forwarded to the strategy; subject to `depositCap()` and
///    `depositsPaused()`. Rejected when the strategy's NAV guard trips (stale oracle or pool/oracle deviation).
///  - Instant withdrawals (withdraw/redeem) while the strategy's idle USDC buffer covers them.
///    ERC-4626 COMPLIANCE: `maxWithdraw(owner)` / `maxRedeem(owner)` return only what the buffer can pay NOW (and 0
///    while the NAV guard trips); withdraw/redeem above them revert.
///  - Otherwise the FIFO queue: `requestRedeem(shares)` moves the shares into vault custody (locked: they cannot be
///    transferred or redeemed twice); the keeper reduces hedge then position, and `processQueue()` burns the shares
///    at the NAV of that moment and reserves their USDC; the receiver calls `claim()`. No cancellation in v1.
///  - Maximum queue time (`maxQueueDelay`, default 24 h, bounds 1 h–7 d): a PENDING request older than this is
///    overdue. While the queue head is overdue, `processQueue` is callable by anyone (liveness if keepers fail) and
///    the monitor raises an alert. The keeper's SLA is to reduce hedge and position in time (sequences S9).
///  - Inflation protection: OZ virtual shares (`_decimalsOffset`) plus dead shares seeded at deployment.
///  - Rounding always favours the vault. No ERC-7540 / 7575 / 6909 / 5143 in v1.
interface ICuratedVault is IERC4626 {
    // ------------------------------------------------------------------ events
    event RedeemRequested(uint256 indexed requestId, address indexed owner, address indexed receiver, uint256 shares);
    event RedeemProcessed(uint256 indexed requestId, uint256 shares, uint256 assets);
    event RedeemClaimed(uint256 indexed requestId, address indexed receiver, uint256 assets);
    event DepositCapSet(uint256 cap);
    event BufferTargetSet(uint256 bufferTargetBps);
    event DepositsPausedSet(bool paused);
    event MaxQueueDelaySet(uint256 maxQueueDelay);

    // ------------------------------------------------------------------ errors
    error CuratedVault__DepositsPaused();
    error CuratedVault__DepositCapExceeded(uint256 assets, uint256 maxAssets);
    error CuratedVault__ZeroShares();
    error CuratedVault__NotClaimable(uint256 requestId, uint8 status);
    error CuratedVault__NotReceiver(uint256 requestId, address caller);
    error CuratedVault__ParameterOutOfBounds();
    error CuratedVault__NotRiskReducing();
    error CuratedVault__NotKeeperAndNotOverdue();

    // ------------------------------------------------------------------ queue
    /// @notice Lock `shares` of msg.sender in the FIFO queue. Returns the request id (ids increase by 1 from 1).
    function requestRedeem(uint256 shares, address receiver) external returns (uint256 requestId);

    /// @notice KEEPER_ROLE, or anyone while the queue head is overdue. Processes pending requests in FIFO order while the strategy's idle USDC covers
    ///         them, up to `maxRequests`. Stops at the first request it cannot pay in full (strict FIFO).
    /// @return processed Number of requests moved to CLAIMABLE.
    function processQueue(uint256 maxRequests) external returns (uint256 processed);

    /// @notice Receiver collects USDC for a CLAIMABLE request.
    function claim(uint256 requestId) external returns (uint256 assets);

    // ------------------------------------------------------------------ views
    function strategy() external view returns (IStrategyManager);
    function getRequest(uint256 requestId) external view returns (RedeemRequest memory);
    function queueHead() external view returns (uint256); // next request id to process
    function queueTail() external view returns (uint256); // last request id issued
    function pendingShares() external view returns (uint256); // shares locked in PENDING requests
    function reservedAssets() external view returns (uint256); // USDC held for CLAIMABLE requests
    function depositCap() external view returns (uint256); // in assets (USDC 1e6)
    function bufferTargetBps() external view returns (uint256); // default 1500, allowed 1000–2000
    function depositsPaused() external view returns (bool);
    function maxQueueDelay() external view returns (uint256); // seconds
    /// @notice True if the request is PENDING and older than `maxQueueDelay`.
    function isOverdue(uint256 requestId) external view returns (bool);

    // ------------------------------------------------------------------ governance
    function setDepositCap(uint256 cap) external; // timelock
    function setBufferTargetBps(uint256 bps) external; // timelock, 1000–2000
    function setMaxQueueDelay(uint256 delay) external; // timelock, 1 h–7 d
    /// @notice Guardian may pause (true). Unpause (false): the timelock, or the Guardian contract when its provenance
    ///         rules allow (design/changes/F1.md). Withdrawals are never paused.
    function setDepositsPaused(bool paused) external;
    /// @notice GUARDIAN_ROLE (the Guardian contract) only: revoke KEEPER_ROLE from `keeper`. Revoke only; granting
    ///         KEEPER_ROLE stays with DEFAULT_ADMIN_ROLE (timelock), which remains the role's admin.
    function revokeKeeper(address keeper) external;
}
