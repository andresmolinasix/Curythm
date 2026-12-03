// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {
    REQUEST_CLAIMABLE,
    REQUEST_CLAIMED,
    REQUEST_PENDING,
    RedeemRequest
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedVault} from "../../src/interfaces/ICuratedVault.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";

/// @notice Minimal working vault over a (mock) strategy: NAV from the strategy, deposits forwarded to it, buffer-limited
///         instant withdrawals, FIFO queue. No access control, no dead-share seeding, no rounding hardening — Lane E
///         (E5) builds the real one; `processQueue` is open to anyone here (the real vault: KEEPER_ROLE, or anyone
///         while the head is overdue). Good enough for keepers (G) and integration flows (I1) to run against.
contract MockCuratedVault is ICuratedVault, ERC4626 {
    using SafeERC20 for IERC20;

    IStrategyManager public immutable strategy;

    mapping(uint256 => RedeemRequest) internal _requests;
    uint256 public queueHead = 1;
    uint256 public queueTail;
    uint256 public pendingShares;
    uint256 public reservedAssets;
    uint256 public depositCap = type(uint256).max;
    uint256 public bufferTargetBps = 1500;
    bool public depositsPaused;
    uint256 public maxQueueDelay = 24 hours;

    constructor(IERC20 usdc, IStrategyManager strategy_) ERC20("Curated Vault Mock", "cvMOCK") ERC4626(usdc) {
        strategy = strategy_;
    }

    // ------------------------------------------------------------------ ERC-4626 overrides
    function totalAssets() public view override(ERC4626, IERC4626) returns (uint256) {
        return strategy.totalNav();
    }

    function maxDeposit(address) public view override(ERC4626, IERC4626) returns (uint256) {
        if (depositsPaused) return 0;
        uint256 assets = totalAssets();
        return depositCap > assets ? depositCap - assets : 0;
    }

    function maxMint(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        return convertToShares(maxDeposit(receiver));
    }

    /// @dev Buffer-limited (ARCHITECTURE §9 ERC-4626 compliance).
    function maxWithdraw(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        return Math.min(super.maxWithdraw(owner), strategy.idleUsdc());
    }

    function maxRedeem(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        return Math.min(super.maxRedeem(owner), convertToShares(strategy.idleUsdc()));
    }

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        super._deposit(caller, receiver, assets, shares);
        IERC20(asset()).safeTransfer(address(strategy), assets);
        strategy.onDeposit(assets);
    }

    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        if (caller != owner) _spendAllowance(owner, caller, shares);
        _burn(owner, shares);
        strategy.payWithdrawal(receiver, assets);
        emit Withdraw(caller, receiver, owner, assets, shares);
    }

    // ------------------------------------------------------------------ queue
    function requestRedeem(uint256 shares, address receiver) external returns (uint256 requestId) {
        if (shares == 0) revert CuratedVault__ZeroShares();
        _transfer(msg.sender, address(this), shares); // locked in custody
        requestId = ++queueTail;
        _requests[requestId] = RedeemRequest({
            owner: msg.sender,
            receiver: receiver,
            shares: shares,
            assets: 0,
            requestedAt: block.timestamp,
            processedAt: 0,
            status: REQUEST_PENDING
        });
        pendingShares += shares;
        emit RedeemRequested(requestId, msg.sender, receiver, shares);
    }

    function processQueue(uint256 maxRequests) external returns (uint256 processed) {
        while (processed < maxRequests && queueHead <= queueTail) {
            RedeemRequest storage r = _requests[queueHead];
            uint256 assets = previewRedeem(r.shares);
            if (assets > strategy.idleUsdc()) break; // strict FIFO
            _burn(address(this), r.shares);
            pendingShares -= r.shares;
            strategy.payWithdrawal(address(this), assets);
            reservedAssets += assets;
            r.assets = assets;
            r.processedAt = block.timestamp;
            r.status = REQUEST_CLAIMABLE;
            emit RedeemProcessed(queueHead, r.shares, assets);
            ++queueHead;
            ++processed;
        }
    }

    function claim(uint256 requestId) external returns (uint256 assets) {
        RedeemRequest storage r = _requests[requestId];
        if (r.status != REQUEST_CLAIMABLE) revert CuratedVault__NotClaimable(requestId, r.status);
        if (msg.sender != r.receiver) revert CuratedVault__NotReceiver(requestId, msg.sender);
        assets = r.assets;
        r.status = REQUEST_CLAIMED;
        reservedAssets -= assets;
        IERC20(asset()).safeTransfer(r.receiver, assets);
        emit RedeemClaimed(requestId, r.receiver, assets);
    }

    function getRequest(uint256 requestId) external view returns (RedeemRequest memory) {
        return _requests[requestId];
    }

    function isOverdue(uint256 requestId) public view returns (bool) {
        RedeemRequest storage r = _requests[requestId];
        return r.status == REQUEST_PENDING && block.timestamp > r.requestedAt + maxQueueDelay;
    }

    // ------------------------------------------------------------------ governance (unguarded in the mock)
    function setDepositCap(uint256 cap) external {
        depositCap = cap;
        emit DepositCapSet(cap);
    }

    function setBufferTargetBps(uint256 bps) external {
        bufferTargetBps = bps;
        emit BufferTargetSet(bps);
    }

    function setMaxQueueDelay(uint256 delay) external {
        maxQueueDelay = delay;
        emit MaxQueueDelaySet(delay);
    }

    function setDepositsPaused(bool paused) external {
        depositsPaused = paused;
        emit DepositsPausedSet(paused);
    }

    // ------------------------------------------------------------------ keepers (F1, design/changes/F1.md)
    /// @dev The mock has no roles: records the last revoked keeper for tests.
    address public lastRevokedKeeper;

    function revokeKeeper(address keeper) external {
        lastRevokedKeeper = keeper;
    }
}
