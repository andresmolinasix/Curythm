// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {NavBreakdown, Position, RangeConfig, RecentreParams} from "../../src/interfaces/CuratedTypes.sol";
import {ILendingAdapter} from "../../src/interfaces/ILendingAdapter.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";

/// @notice Holds idle USDC for real; everything else (position, ETH, hedge) is a settable number added to NAV.
///         Keeper actions only count calls and emit the interface events.
contract MockStrategyManager is IStrategyManager {
    using SafeERC20 for IERC20;

    IERC20 public immutable usdc;
    address public hook;
    address public vault;
    PoolKey internal _poolKey;
    Position internal _position;
    RangeConfig internal _rangeConfig;
    ISwapAdapter public swapAdapter;
    ILendingAdapter public lendingAdapter;
    bool public lendingEnabled;
    bool public fallbackActive;
    bool public isPulled;
    bool public exitMode;
    uint256 public idleEth;
    address public venueDepositAddress;
    uint256 public maxMarginTransferUsdc = type(uint256).max;
    uint256 public marginSent;
    uint256 public marginReturned;

    /// @dev NAV of everything except idle USDC (position + idle ETH + hedge − costs), USDC 1e6.
    int256 public otherNav;
    /// @dev When true, nav()/totalNav() revert like a tripped deviation/staleness guard.
    bool public navGuardTripped;
    bool public recentreNeeded;
    uint256 public recentreCount;
    uint256 public reduceCount;

    constructor(IERC20 usdc_) {
        usdc = usdc_;
    }

    // ------------------------------------------------------------------ test helpers
    function setVault(address v) external {
        vault = v;
    }

    function setHook(address h) external {
        hook = h;
    }

    function setOtherNav(int256 v) external {
        otherNav = v;
    }

    function setNavGuardTripped(bool t) external {
        navGuardTripped = t;
    }

    function setRecentreNeeded(bool n) external {
        recentreNeeded = n;
    }

    function setActivePosition(Position calldata p) external {
        _position = p;
    }

    // ------------------------------------------------------------------ views
    function poolKey() external view returns (PoolKey memory) {
        return _poolKey;
    }

    function activePosition() external view returns (Position memory) {
        return _position;
    }

    function rangeConfig() external view returns (RangeConfig memory) {
        return _rangeConfig;
    }

    function idleUsdc() public view returns (uint256) {
        return usdc.balanceOf(address(this));
    }

    function nav() public view returns (NavBreakdown memory n) {
        if (navGuardTripped) revert StrategyManager__PoolOracleDeviation(0, 0, 0);
        n.idleUsdc = idleUsdc();
        n.hedgeEquity = otherNav;
        int256 total = int256(n.idleUsdc) + otherNav;
        n.total = total > 0 ? uint256(total) : 0;
    }

    function totalNav() external view returns (uint256) {
        return nav().total;
    }

    function shouldRecentre() external view returns (bool, uint8) {
        return (recentreNeeded, recentreNeeded ? 1 : 0);
    }

    function targetRange() external view returns (int24, int24) {
        return (_position.tickLower, _position.tickUpper);
    }

    // ------------------------------------------------------------------ keeper
    function recentre(RecentreParams calldata) external {
        if (!recentreNeeded) revert StrategyManager__RecentreNotNeeded();
        recentreNeeded = false;
        ++recentreCount;
        emit Recentred(0, 0, _position.tickLower, _position.tickUpper, _position.liquidity, 0, 0, 0);
    }

    function pokeEdge() external {}

    function deployIdle(RecentreParams calldata) external {
        emit IdleDeployed(0, 0, 0);
    }

    function reducePosition(uint256 usdcNeeded, RecentreParams calldata) external {
        ++reduceCount;
        emit PositionReduced(0, usdcNeeded);
    }

    function pull() external {
        if (!fallbackActive) revert StrategyManager__FallbackNotActive();
        isPulled = true;
        emit LiquidityPulled(_position.liquidity, idleEth, idleUsdc());
    }

    function restore(RecentreParams calldata) external {
        if (exitMode) revert StrategyManager__ExitMode();
        if (!isPulled) revert StrategyManager__NothingToRestore();
        isPulled = false;
        emit LiquidityRestored(_position.tickLower, _position.tickUpper, _position.liquidity);
    }

    function sendMarginToVenue(uint256 amount) external {
        if (venueDepositAddress == address(0)) revert StrategyManager__VenueNotSet();
        if (amount > maxMarginTransferUsdc) {
            revert StrategyManager__MarginTransferTooLarge(amount, maxMarginTransferUsdc);
        }
        marginSent += amount;
        usdc.safeTransfer(venueDepositAddress, amount);
        emit MarginSentToVenue(venueDepositAddress, amount, marginSent);
    }

    function returnMarginFromVenue(uint256 amount) external {
        marginReturned += amount;
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        emit MarginReturnedFromVenue(msg.sender, amount, marginReturned);
    }

    // ------------------------------------------------------------------ vault
    function onDeposit(uint256 assets) external {
        if (msg.sender != vault) revert StrategyManager__NotVault(msg.sender);
        emit DepositReceived(assets);
    }

    function payWithdrawal(address to, uint256 assets) external {
        if (msg.sender != vault) revert StrategyManager__NotVault(msg.sender);
        uint256 available = idleUsdc();
        if (assets > available) revert StrategyManager__InsufficientIdleUsdc(assets, available);
        usdc.safeTransfer(to, assets);
        emit WithdrawalPaid(to, assets);
    }

    // ------------------------------------------------------------------ governance
    function setFallbackActive(bool active) external {
        fallbackActive = active;
        emit FallbackActiveSet(active);
    }

    function setExitMode(bool e) external {
        exitMode = e;
        if (e) isPulled = true;
        emit ExitModeSet(e);
    }

    function setVenueDepositAddress(address a) external {
        venueDepositAddress = a;
        emit VenueDepositAddressSet(a);
    }

    function setMaxMarginTransfer(uint256 m) external {
        maxMarginTransferUsdc = m;
        emit MaxMarginTransferSet(m);
    }

    function setRangeConfig(RangeConfig calldata c) external {
        _rangeConfig = c;
        emit RangeConfigSet(c);
    }

    function setSwapAdapter(ISwapAdapter a) external {
        swapAdapter = a;
        emit SwapAdapterSet(address(a));
    }

    function setLendingAdapter(ILendingAdapter a, bool enabled) external {
        lendingAdapter = a;
        lendingEnabled = enabled;
        emit LendingAdapterSet(address(a), enabled);
    }

    // ------------------------------------------------------------------ IUnlockCallback
    function unlockCallback(bytes calldata) external pure returns (bytes memory) {
        return "";
    }

    // ------------------------------------------------------------------ keepers (F1, design/changes/F1.md)
    /// @dev The mock has no roles: records the last revoked keeper for tests.
    address public lastRevokedKeeper;

    function revokeKeeper(address keeper) external {
        lastRevokedKeeper = keeper;
    }
}
