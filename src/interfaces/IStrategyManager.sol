// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {NavBreakdown, Position, RangeConfig, RecentreParams} from "./CuratedTypes.sol";
import {ICuratedEvents} from "./ICuratedEvents.sol";
import {ILendingAdapter} from "./ILendingAdapter.sol";
import {ISwapAdapter} from "./ISwapAdapter.sol";

/// @title IStrategyManager — owns all pool liquidity, runs the RangePolicy and the fallback, reports NAV
/// @notice The only address the hook lets add/remove liquidity (ARCHITECTURE §3, §4); it calls the PoolManager
///         inside its own `unlockCallback`. Holds every vault asset except USDC reserved for processed queue
///         requests: the LP position, idle ETH/USDC (including the withdrawal buffer) and, via the hedge reporter,
///         hedge equity. Hence vault NAV = strategy NAV (ARCHITECTURE §9 invariant).
///
///         RangePolicy (§7): fixed width (≈ −4.6% / +4.3% around the oracle price). Re-centre when the price is
///         outside the band, or within `edgeBufferBps` of an edge for `edgeDwell` seconds (hysteresis). Method A
///         (default): remove → swap the imbalance on an external venue (ISwapAdapter; never this pool) with a
///         slippage bound → re-add centred. Method B: one-sided band beyond the price (flag, off by default).
///         Every re-centre, pull and restore is followed by `HedgeIntentRaised`.
///
///         Fallback (§8): only while `fallbackActive()`; the monitor computes r = σ_1h/σ_fee,24h off-chain each hour
///         and the keeper calls `pull()` (r > θ_pull) or `restore()` (r ≤ θ_pull). Pulled capital stays here as plain
///         ETH/USDC — no swap, no other pool, no lending in v1. Exit mode (guardian) pulls and blocks `restore`.
///
///         Hedge margin (§10, v1.4): there is no on-chain Reserve. Margin is vault capital moved by the hedge keeper
///         to the venue (`sendMarginToVenue`) and back (`returnMarginFromVenue`). NAV counts it as hedge equity once
///         the venue credits it, and as `marginInTransit` until then, using the cumulative counters in HedgeReport.
interface IStrategyManager is IUnlockCallback, ICuratedEvents {
    // ------------------------------------------------------------------ events
    event Recentred(
        int24 oldTickLower,
        int24 oldTickUpper,
        int24 newTickLower,
        int24 newTickUpper,
        uint128 liquidity,
        uint8 method,
        uint256 swapAmountIn,
        uint256 swapAmountOut
    );
    event EdgeDwellStarted(int24 tick, uint256 timestamp);
    event EdgeDwellCleared(int24 tick);
    event LiquidityPulled(uint128 liquidity, uint256 amountEth, uint256 amountUsdc);
    event LiquidityRestored(int24 tickLower, int24 tickUpper, uint128 liquidity);
    event IdleDeployed(uint256 usdcIn, uint256 ethBought, uint128 liquidityAdded);
    event PositionReduced(uint128 liquidityRemoved, uint256 usdcRaised);
    event FallbackActiveSet(bool active);
    event DepositReceived(uint256 assets);
    event WithdrawalPaid(address indexed to, uint256 assets);
    event RangeConfigSet(RangeConfig config);
    event SwapAdapterSet(address indexed adapter);
    event LendingAdapterSet(address indexed adapter, bool enabled);
    event ExitModeSet(bool exitMode);
    event MarginSentToVenue(address indexed to, uint256 amount, uint256 cumulativeSent);
    event MarginReturnedFromVenue(address indexed from, uint256 amount, uint256 cumulativeReturned);
    event VenueDepositAddressSet(address indexed venueDepositAddress);
    event MaxMarginTransferSet(uint256 maxMarginTransferUsdc);

    // ------------------------------------------------------------------ errors
    error StrategyManager__NotVault(address caller);
    error StrategyManager__NotPoolManager(address caller);
    error StrategyManager__PoolOracleDeviation(uint256 poolPrice, uint256 oraclePrice, uint256 maxDeviationBps);
    error StrategyManager__OracleStale();
    error StrategyManager__SlippageExceeded(uint256 amountOut, uint256 minAmountOut);
    error StrategyManager__DeadlineExpired();
    error StrategyManager__RecentreNotNeeded();
    error StrategyManager__FallbackNotActive();
    error StrategyManager__LiquidityPulled();
    error StrategyManager__NothingToRestore();
    error StrategyManager__InsufficientIdleUsdc(uint256 requested, uint256 available);
    error StrategyManager__ParameterOutOfBounds();
    error StrategyManager__NotRiskReducing();
    error StrategyManager__ExitMode();
    error StrategyManager__MarginTransferTooLarge(uint256 amount, uint256 max);
    error StrategyManager__VenueNotSet();

    // ------------------------------------------------------------------ views
    function hook() external view returns (address);
    function vault() external view returns (address);
    function poolKey() external view returns (PoolKey memory);
    function activePosition() external view returns (Position memory);
    function rangeConfig() external view returns (RangeConfig memory);
    function swapAdapter() external view returns (ISwapAdapter);
    function lendingAdapter() external view returns (ILendingAdapter);
    function lendingEnabled() external view returns (bool);
    function fallbackActive() external view returns (bool);
    function isPulled() external view returns (bool);
    function idleUsdc() external view returns (uint256);
    function idleEth() external view returns (uint256);
    function exitMode() external view returns (bool);
    function venueDepositAddress() external view returns (address);
    function maxMarginTransferUsdc() external view returns (uint256);
    /// @notice Cumulative USDC sent to the venue address / returned from it (1e6).
    function marginSent() external view returns (uint256);
    function marginReturned() external view returns (uint256);

    /// @notice NAV at the oracle price (§9). Reverts if the oracle is stale or the pool deviates from the oracle by
    ///         more than `maxPoolOracleDeviationBps`, so deposits and withdrawals priced from it are rejected too.
    function nav() external view returns (NavBreakdown memory);

    /// @notice NAV total in USDC (1e6); same guards as `nav()`. Used as the vault's `totalAssets()`.
    function totalNav() external view returns (uint256);

    /// @notice Whether the RangePolicy wants a re-centre now, and why (0 none, 1 out of band, 2 edge dwell elapsed).
    function shouldRecentre() external view returns (bool needed, uint8 reason);

    /// @notice The band the policy would centre on at the current oracle price.
    function targetRange() external view returns (int24 tickLower, int24 tickUpper);

    // ------------------------------------------------------------------ keeper (KEEPER_ROLE)

    /// @notice Re-centre per the RangePolicy; also deploys idle USDC above the buffer target (E7). Reverts
    ///         `StrategyManager__RecentreNotNeeded` unless `shouldRecentre()` or idle capital is above target.
    function recentre(RecentreParams calldata params) external;

    /// @notice Record/clear the edge-dwell timer (hysteresis). Callable by anyone; state only.
    function pokeEdge() external;

    /// @notice Deploy idle USDC above the buffer target into the position (batching, E7).
    function deployIdle(RecentreParams calldata params) external;

    /// @notice Remove liquidity and swap ETH → USDC externally to raise `usdcNeeded` for the withdrawal queue.
    ///         The keeper reduces the hedge first (§10), then calls this, then `vault.processQueue()`.
    function reducePosition(uint256 usdcNeeded, RecentreParams calldata params) external;

    /// @notice Fallback: remove all liquidity and hold ETH/USDC. Only while `fallbackActive()`.
    function pull() external;

    /// @notice Fallback: re-add liquidity centred at the oracle price. Only while pulled and not in exit mode.
    function restore(RecentreParams calldata params) external;

    /// @notice Hedge keeper: send idle USDC to the venue deposit address (≤ maxMarginTransferUsdc per call).
    function sendMarginToVenue(uint256 amount) external;

    /// @notice Hedge keeper: return USDC withdrawn from the venue (pulled from msg.sender with transferFrom).
    function returnMarginFromVenue(uint256 amount) external;

    // ------------------------------------------------------------------ vault (only the vault)

    /// @notice Vault forwarded `assets` USDC from a deposit; it stays idle until the next re-centre / batch.
    function onDeposit(uint256 assets) external;

    /// @notice Pay `assets` USDC from idle USDC (the buffer) to `to`. Reverts if idle USDC is short.
    function payWithdrawal(address to, uint256 assets) external;

    // ------------------------------------------------------------------ governance
    /// @notice Guardian may activate (true). Deactivate (false): the timelock, or the Guardian contract when its
    ///         provenance rules allow (design/changes/F1.md).
    function setFallbackActive(bool active) external;
    /// @notice Guardian may enter (true: pull, block restore); only the timelock may leave (false). Withdrawals stay open.
    function setExitMode(bool exitMode_) external;
    function setVenueDepositAddress(address venueDepositAddress_) external; // timelock
    function setMaxMarginTransfer(uint256 maxMarginTransferUsdc_) external; // timelock
    function setRangeConfig(RangeConfig calldata config) external; // timelock, bounds in code
    function setSwapAdapter(ISwapAdapter adapter) external; // timelock
    function setLendingAdapter(ILendingAdapter adapter, bool enabled) external; // timelock; enabled = false in v1
    /// @notice GUARDIAN_ROLE (the Guardian contract) only: revoke KEEPER_ROLE from `keeper`. Revoke only; granting
    ///         KEEPER_ROLE stays with DEFAULT_ADMIN_ROLE (timelock), which remains the role's admin.
    function revokeKeeper(address keeper) external;
}
