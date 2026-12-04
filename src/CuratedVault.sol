// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {RedeemRequest} from "./interfaces/CuratedTypes.sol";
import {ICuratedVault} from "./interfaces/ICuratedVault.sol";
import {IStrategyManager} from "./interfaces/IStrategyManager.sol";
import {Roles} from "./interfaces/Roles.sol";

/// @title CuratedVault (vault-lite, DEMO 2026-12-03) — ERC-4626 over the StrategyManager's NAV
/// @notice DEMO SCOPE (owner, 2026-12-03): synchronous deposit and buffer withdrawals only. The redeem queue
///         (`requestRedeem`, `processQueue`, `claim`, `isOverdue`) reverts `CuratedVault__NotImplemented`; dead shares
///         at deployment are not seeded yet. Lane E takes this file over through the normal process.
///         - totalAssets() = strategy.totalNav() (USDC 1e6). The vault holds no USDC: deposits are forwarded to the
///           strategy, withdrawals are paid by it from its idle buffer. A tripped NAV guard reverts deposit and
///           withdraw; maxDeposit/maxMint/maxWithdraw/maxRedeem return 0 instead.
///         - Haircut h = 10 bps, always against the caller: deposit/mint priced at NAV·(1 + h), withdraw/redeem at
///           NAV·(1 − h). The direction follows the rounding OZ asks for (Floor shares / Ceil assets = entering,
///           Ceil shares / Floor assets = leaving), so convertToShares/convertToAssets also show the haircut.
///         - Inflation protection: `_decimalsOffset() = 6` (virtual shares).
///         - Roles: DEFAULT_ADMIN = the timelock; GUARDIAN_ROLE = the Guardian contract (pause, unpause per its
///           provenance rules, revokeKeeper); KEEPER_ROLE reserved for the queue.
contract CuratedVault is ICuratedVault, ERC4626, AccessControl {
    using SafeERC20 for IERC20;

    uint256 public constant HAIRCUT_BPS = 10;
    uint256 internal constant BPS = 10_000;
    uint256 public constant MIN_BUFFER_TARGET_BPS = 1000;
    uint256 public constant MAX_BUFFER_TARGET_BPS = 2000;
    uint256 public constant MIN_MAX_QUEUE_DELAY = 1 hours;
    /// @notice Owner decision (F2, 2026-12-03): maxQueueDelay ≤ 24 h.
    uint256 public constant MAX_MAX_QUEUE_DELAY = 24 hours;

    IStrategyManager public immutable strategy;

    uint256 public depositCap = type(uint256).max;
    uint256 public bufferTargetBps = 1500;
    uint256 public maxQueueDelay = 24 hours;
    bool public depositsPaused;

    /// @notice Queue functions are out of the demo scope.
    error CuratedVault__NotImplemented();
    error CuratedVault__ZeroAddress();

    constructor(IERC20 asset_, IStrategyManager strategy_, address admin)
        ERC20("Curated USDC Vault", "cvUSDC")
        ERC4626(asset_)
    {
        if (address(asset_) == address(0) || address(strategy_) == address(0) || admin == address(0)) {
            revert CuratedVault__ZeroAddress();
        }
        strategy = strategy_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    // ================================================================== ERC-4626 accounting

    /// @inheritdoc ERC4626
    /// @dev Reverts while the strategy's NAV guard trips (stale/held oracle or pool/oracle deviation).
    function totalAssets() public view override(ERC4626, IERC4626) returns (uint256) {
        return strategy.totalNav();
    }

    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }

    /// @dev Floor = entering (deposit): price NAV·(1+h). Ceil = leaving (withdraw): price NAV·(1−h).
    function _convertToShares(uint256 assets, Math.Rounding rounding) internal view override returns (uint256) {
        bool leaving = Math.unsignedRoundsUp(rounding);
        uint256 priceBps = leaving ? BPS - HAIRCUT_BPS : BPS + HAIRCUT_BPS;
        return
            Math.mulDiv(assets * BPS, totalSupply() + 10 ** _decimalsOffset(), (totalAssets() + 1) * priceBps, rounding);
    }

    /// @dev Ceil = entering (mint): price NAV·(1+h). Floor = leaving (redeem): price NAV·(1−h).
    function _convertToAssets(uint256 shares, Math.Rounding rounding) internal view override returns (uint256) {
        bool entering = Math.unsignedRoundsUp(rounding);
        uint256 priceBps = entering ? BPS + HAIRCUT_BPS : BPS - HAIRCUT_BPS;
        return
            Math.mulDiv(shares * priceBps, totalAssets() + 1, (totalSupply() + 10 ** _decimalsOffset()) * BPS, rounding);
    }

    // ================================================================== limits

    /// @notice 0 while paused or while the NAV guard trips; else the room under `depositCap`.
    function maxDeposit(address) public view override(ERC4626, IERC4626) returns (uint256) {
        if (depositsPaused) return 0;
        (bool ok, uint256 nav) = _tryNav();
        if (!ok) return 0;
        if (depositCap == type(uint256).max) return type(uint256).max; // no cap
        return nav >= depositCap ? 0 : depositCap - nav;
    }

    function maxMint(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        uint256 room = maxDeposit(receiver);
        if (room == 0) return 0;
        if (room == type(uint256).max) return type(uint256).max;
        return _convertToShares(room, Math.Rounding.Floor);
    }

    /// @notice What the strategy's idle buffer can pay now (0 while the NAV guard trips).
    function maxWithdraw(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        (bool ok,) = _tryNav();
        if (!ok) return 0;
        return Math.min(previewRedeem(balanceOf(owner)), strategy.idleUsdc());
    }

    /// @notice Shares whose redemption the idle buffer can pay now (0 while the NAV guard trips).
    function maxRedeem(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        (bool ok,) = _tryNav();
        if (!ok) return 0;
        // Floor at the leaving price: redeeming these pays ≤ idle.
        uint256 payable_ = Math.mulDiv(
            strategy.idleUsdc() * BPS,
            totalSupply() + 10 ** _decimalsOffset(),
            (totalAssets() + 1) * (BPS - HAIRCUT_BPS),
            Math.Rounding.Floor
        );
        return Math.min(balanceOf(owner), payable_);
    }

    // ================================================================== deposit / withdraw

    function deposit(uint256 assets, address receiver) public override(ERC4626, IERC4626) returns (uint256) {
        _checkDeposit(assets);
        return super.deposit(assets, receiver);
    }

    function mint(uint256 shares, address receiver) public override(ERC4626, IERC4626) returns (uint256) {
        _checkDeposit(previewMint(shares));
        return super.mint(shares, receiver);
    }

    /// @dev Pull USDC, mint, forward the USDC to the strategy and notify it.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        if (shares == 0) revert CuratedVault__ZeroShares();
        super._deposit(caller, receiver, assets, shares);
        IERC20(asset()).safeTransfer(address(strategy), assets);
        strategy.onDeposit(assets);
    }

    /// @dev Burn, then the strategy pays `receiver` from its idle buffer.
    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        if (shares == 0) revert CuratedVault__ZeroShares();
        if (caller != owner) _spendAllowance(owner, caller, shares);
        _burn(owner, shares);
        strategy.payWithdrawal(receiver, assets);
        emit Withdraw(caller, receiver, owner, assets, shares);
    }

    function _checkDeposit(uint256 assets) internal view {
        if (depositsPaused) revert CuratedVault__DepositsPaused();
        uint256 nav = totalAssets(); // reverts while the NAV guard trips
        uint256 room = nav >= depositCap ? 0 : depositCap - nav;
        if (assets > room) revert CuratedVault__DepositCapExceeded(assets, room);
    }

    function _tryNav() internal view returns (bool ok, uint256 nav) {
        try strategy.totalNav() returns (uint256 n) {
            return (true, n);
        } catch {
            return (false, 0);
        }
    }

    // ================================================================== queue (out of demo scope)

    function requestRedeem(uint256, address) external pure returns (uint256) {
        revert CuratedVault__NotImplemented();
    }

    function processQueue(uint256) external pure returns (uint256) {
        revert CuratedVault__NotImplemented();
    }

    function claim(uint256) external pure returns (uint256) {
        revert CuratedVault__NotImplemented();
    }

    function isOverdue(uint256) external pure returns (bool) {
        revert CuratedVault__NotImplemented();
    }

    function getRequest(uint256) external pure returns (RedeemRequest memory r) {
        return r;
    }

    function queueHead() external pure returns (uint256) {
        return 1;
    }

    function queueTail() external pure returns (uint256) {
        return 0;
    }

    function pendingShares() external pure returns (uint256) {
        return 0;
    }

    function reservedAssets() external pure returns (uint256) {
        return 0;
    }

    // ================================================================== governance

    function setDepositCap(uint256 cap) external onlyRole(DEFAULT_ADMIN_ROLE) {
        depositCap = cap;
        emit DepositCapSet(cap);
    }

    function setBufferTargetBps(uint256 bps) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (bps < MIN_BUFFER_TARGET_BPS || bps > MAX_BUFFER_TARGET_BPS) revert CuratedVault__ParameterOutOfBounds();
        bufferTargetBps = bps;
        emit BufferTargetSet(bps);
    }

    function setMaxQueueDelay(uint256 delay) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (delay < MIN_MAX_QUEUE_DELAY || delay > MAX_MAX_QUEUE_DELAY) revert CuratedVault__ParameterOutOfBounds();
        maxQueueDelay = delay;
        emit MaxQueueDelaySet(delay);
    }

    /// @notice The timelock or the Guardian contract, both directions (the Guardian enforces its provenance rules
    ///         for unpausing; design/roles.md). Withdrawals are never paused.
    function setDepositsPaused(bool paused) external {
        if (!hasRole(DEFAULT_ADMIN_ROLE, msg.sender) && !hasRole(Roles.GUARDIAN_ROLE, msg.sender)) {
            revert AccessControlUnauthorizedAccount(msg.sender, Roles.GUARDIAN_ROLE);
        }
        depositsPaused = paused;
        emit DepositsPausedSet(paused);
    }

    /// @notice GUARDIAN_ROLE only: revoke KEEPER_ROLE from `keeper`. Never grants.
    function revokeKeeper(address keeper) external onlyRole(Roles.GUARDIAN_ROLE) {
        _revokeRole(Roles.KEEPER_ROLE, keeper);
    }
}
