// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {
    NavBreakdown,
    OracleState,
    Position,
    RECENTRE_METHOD_A,
    RECENTRE_METHOD_B,
    RangeConfig,
    RecentreParams,
    WAD
} from "./interfaces/CuratedTypes.sol";
import {ICuratedHook} from "./interfaces/ICuratedHook.sol";
import {ILendingAdapter} from "./interfaces/ILendingAdapter.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {IRiskEngine} from "./interfaces/IRiskEngine.sol";
import {IStrategyManager} from "./interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "./interfaces/ISwapAdapter.sol";
import {Roles} from "./interfaces/Roles.sol";
import {LPMath} from "./libraries/LPMath.sol";
import {RecentreLib} from "./libraries/RecentreLib.sol";
import {StrategyMath} from "./libraries/StrategyMath.sol";
import {StrategyState} from "./libraries/StrategyState.sol";

/// @notice The held-update view approved in design/changes/A4-held-update.md.
/// @dev TEMPORARY: replace with `IPriceOracle.heldSince()` after the A4 re-tag of `v1-frozen` (E1, integrator
///      ANSWER 2026-12-03). Kept in this one place so the switch is a one-line change.
interface IHeldOracle {
    /// @notice First rejection time of the update the A1 recovery bound is holding; 0 when nothing is held.
    function heldSince() external view returns (uint256);
}

/// @title StrategyManager — owns the pool liquidity, values it at the oracle price, guards NAV (task E1)
/// @notice The only address the CuratedHook lets add or remove liquidity (ARCHITECTURE §3, §4). It calls the
///         PoolManager inside its own `unlockCallback`, and only for an unlock it started itself. One active range.
///
///         **NAV (ARCHITECTURE §9).** Everything is valued at the **oracle** price, never the pool price: the
///         position's token amounts come from `LPMath` at the oracle's `sqrtPriceX96`, and ETH (in the position and
///         idle) is valued at the oracle's `price`. The pool price is used only by the pool-vs-oracle guard.
///         `nav()` / `totalNav()` revert, so the vault's deposits and withdrawals priced from them revert too:
///         - `StrategyManager__OracleStale()` if the oracle has no valid price, is older than the hook's
///           `config().maxOracleAge` (one source for price and NAV staleness, ARCHITECTURE §12: 360 s), or holds a
///           bound-rejected update (`heldSince() != 0`, A4). Automatic price-safety reverts that no role can trigger;
///         - `StrategyManager__PoolOracleDeviation(...)` if the pool price deviates from the oracle by more than
///           `RangeConfig.maxPoolOracleDeviationBps`.
///         If the hook or the oracle call itself fails, NAV reverts too (fail-closed).
///
///         **Pool-vs-oracle guard on every add (threat T25, T6).** Every liquidity add runs the same oracle checks and
///         deviation guard first, so liquidity is never added at a pool price the oracle disagrees with, including
///         the first add into a pool initialized at a manipulated price. Removals are not guarded (pull/exit must
///         always work).
///
///         **Deviation bound (owner, 2026-12-03; provisional until I3 re-measures on more days).** Default 100 bps,
///         timelock range [50, 500]. Method: H1 replay fixture (`test/fixtures/replay/`, Base 0.30 %, 2026-11-21
///         06:00–07:00 UTC, G1's high-volatility hour: 428 oracle pushes, 176 swaps); at every event, the latest pool
///         sqrtPrice vs the latest oracle sqrtPriceX96. After each swap (n = 176): p50 25.6, p90 32.7, p99 36.2,
///         max 37.1 bps; at every event (n = 588): p50 23.7, p90 33.9, p99 38.3, max 39.4 bps. Cross-check
///         (`test/fixtures/gap_swaps.json`, 280 swaps, 2026-10, pool vs Binance 1 s, not the oracle): p99 54.5,
///         max 73.1 bps. Expected band: fee 0.30 % + protocol fee (≈ 35 bps) + oracle lag up to the 10 bps deviation
///         push band. 100 bps ≈ 2.5× the replay maximum; a floor below 50 bps would block deposits and withdrawals
///         in normal trading.
///
/// @dev Scope E1: positions, the add/remove path, NAV and its guards, the range config, roles (`revokeKeeper`), the
///      vault binding and the vault's `onDeposit` / `payWithdrawal`. E2: the RangePolicy, Method A (`recentre`,
///      `pokeEdge`, `shouldRecentre`, `targetRange`, `setSwapAdapter`, the minimum interval between re-centres), with
///      its logic in the external libraries `RecentreLib` and `StrategyMath` over the shared `StrategyState`
///      (design/changes/E2-size.md). Functions owned by later tasks revert `StrategyManager__NotImplemented()`:
///      E7 `deployIdle`; E4 `pull`, `restore`, `setFallbackActive`, `setExitMode` (and the minimum interval between
///      pulls); E5/E7 `reducePosition`; E6 `sendMarginToVenue`, `returnMarginFromVenue`, `setVenueDepositAddress`,
///      `setMaxMarginTransfer`; `setLendingAdapter` (off in v1). Method B is not built: `recentre` reverts
///      `NotImplemented` while `RangeConfig.method` is B. NAV terms from later tasks are 0 here: `hedgeEquity`,
///      `marginInTransit` (E6), `accruedCosts`.
///
///      **Out-of-band re-centre: the empty pool is repriced to the oracle (owner, 2026-12-04, option (a)).** The
///      strategy is the pool's only LP, so once the price leaves the band nothing anchors the pool price, and the
///      guard would reject the re-add. `recentre` removes everything, swaps the imbalance on the external venue, then
///      in ONE unlock of its own moves the now-empty pool to the signed oracle sqrtPrice with a zero-liquidity
///      price-limit swap (exact input 1 wei: no value moves) and re-adds centred; the deviation guard is checked
///      again after the add. Constraints: position empty, keeper path only, oracle fresh and not held. ARCHITECTURE
///      §7 "never in the strategy's own pool" is read as "no value-moving rebalance swap in our own pool": the
///      imbalance swap still goes to the external venue. T25: the guard checks the add target is the signed oracle
///      price. E4 `restore` and E7 `deployIdle` use the same mechanism.
///
///      Idle balances are internal accounting (`idleEth` / `idleUsdc`), not `balanceOf`: tokens sent here directly
///      are not counted in NAV.
///
///      **Uncollected pool fees are in NAV, live (owner, 2026-12-03).** `positionValue` = principal + fees owed to the
///      position, both at the oracle price. Fees owed are computed exactly as the PoolManager will pay them on the next
///      add or remove (v4 `Position.update`): (feeGrowthInside − feeGrowthInsideLast) × L / 2¹²⁸ per token, from
///      `StateLibrary.getFeeGrowthInside` and the position's stored `feeGrowthInside*LastX128`; no state change. So
///      NAV doesn't jump when fees are collected. A `PoolManager.donate` to the pool (T26, ungated) is fee growth for
///      the in-range position, which is only the strategy's: it raises NAV at once, for the holders at that moment.
///      E5's `test_donate_cannotSkewNavPerShare` builds on this: a donation only adds value to existing shares, and
///      the 10 bps deposit/withdraw haircut is what prices a deposit-before / withdraw-after round trip around it.
contract StrategyManager is IStrategyManager, AccessControl, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using SafeCast for int256;
    using StateLibrary for IPoolManager;

    // ------------------------------------------------------------------ constants

    /// @notice Pool tick spacing (ARCHITECTURE §3).
    int24 public constant TICK_SPACING = 60;
    /// @notice Salt of the strategy's single active position in the PoolManager.
    bytes32 public constant POSITION_SALT = keccak256("CURATED_STRATEGY_POSITION");

    /// @notice Bounds on `RangeConfig.maxPoolOracleDeviationBps` (owner, 2026-12-03; provisional until I3).
    uint256 public constant MIN_POOL_ORACLE_DEVIATION_BPS = 50;
    uint256 public constant MAX_POOL_ORACLE_DEVIATION_BPS = 500;
    /// @notice Default pool-vs-oracle deviation bound (see the contract NatSpec for the method and numbers).
    uint256 public constant DEFAULT_POOL_ORACLE_DEVIATION_BPS = 100;
    /// @notice Bounds on each band width (`widthBelowBps`, `widthAboveBps`); deploy default 461 / 433 (the
    ///         ARCHITECTURE §12.3 shape [0.9539·P, 1.0433·P]). `edgeBufferBps` ≤ half the narrower width. Provisional
    ///         until I3 (integrator ANSWER E2, 2026-12-04): the research backtest doesn't model edge dwell, so the edge
    ///         buffer and T_edge bounds are not data-derived yet.
    uint256 public constant MIN_WIDTH_BPS = 100;
    uint256 public constant MAX_WIDTH_BPS = 2000;
    /// @notice `edgeDwell` (T_edge) at most one hour (provisional until I3).
    uint256 public constant MAX_EDGE_DWELL = 1 hours;
    /// @notice Bounds on the external-swap slippage bound; deploy default 50 bps (backtest swap cost 6.25 bps).
    ///         Provisional until I3.
    uint256 public constant MIN_SLIPPAGE_BPS = 5;
    uint256 public constant MAX_SLIPPAGE_BPS = 200;
    /// @notice Minimum interval between re-centres: default 5 min, timelock range [60 s, 1 h] (provisional until I3).
    ///         It limits churn by a misbehaving keeper (T7: each re-centre costs up to `maxSlippageBps`) without
    ///         slowing the 1-minute keeper; the passive backtest re-centres about 0.4 times a day.
    uint256 public constant DEFAULT_MIN_RECENTRE_INTERVAL = 5 minutes;
    uint256 public constant MIN_MIN_RECENTRE_INTERVAL = 60 seconds;
    uint256 public constant MAX_MIN_RECENTRE_INTERVAL = 1 hours;

    uint256 internal constant BPS = 10_000;
    /// @dev ETH wei × price (USDC per ETH, 1e18) / 1e30 = USDC (1e6).
    uint256 internal constant ETH_VALUE_DIVISOR = 1e30;

    // ------------------------------------------------------------------ errors (contract-local)

    /// @notice A function owned by a later lane-E task (E2–E7) that is not built yet.
    error StrategyManager__NotImplemented();
    /// @notice `unlockCallback` reached without an unlock this contract started.
    error StrategyManager__UnexpectedUnlock();
    /// @notice `bindVault` was already called.
    error StrategyManager__VaultAlreadyBound();
    /// @notice An add on a range other than the single active one, or an invalid range.
    error StrategyManager__InvalidRange(int24 tickLower, int24 tickUpper);
    /// @notice A removal larger than the active liquidity, or a zero liquidity amount.
    error StrategyManager__InvalidLiquidity(uint128 liquidity);
    /// @notice An add needs more idle ETH than the strategy holds.
    error StrategyManager__InsufficientIdleEth(uint256 requested, uint256 available);
    /// @notice `onDeposit` was called before the vault transferred the USDC.
    error StrategyManager__DepositNotReceived(uint256 assets, uint256 unaccounted);
    /// @notice Native ETH from anyone but the PoolManager.
    error StrategyManager__UnexpectedEth(address sender);

    /// @notice A keeper swap with no swap adapter set.
    error StrategyManager__SwapAdapterNotSet();
    /// @notice `recentre` before `lastRecentre + minRecentreInterval`.
    error StrategyManager__RecentreTooSoon(uint256 nextAllowed);

    // ------------------------------------------------------------------ events (contract-local)

    /// @notice The minimum interval between re-centres changed (constructor default, then the timelock).
    event MinRecentreIntervalSet(uint256 interval);

    /// @notice One-time vault binding.
    event VaultBound(address indexed vault);

    // ------------------------------------------------------------------ immutables

    IPoolManager public immutable poolManager;
    ICuratedHook internal immutable _hook;
    IERC20 public immutable usdc;
    PoolId public immutable poolId;

    // ------------------------------------------------------------------ storage

    /// @dev All mutable state (vault, position, range config, idle balances), one struct shared with the feature
    ///      libraries (design/changes/E2-size.md).
    StrategyState internal _s;

    /// @dev Set for the duration of an unlock this contract started; `unlockCallback` requires it.
    bool internal transient _unlocking;

    // ------------------------------------------------------------------ modifiers

    modifier onlyVault() {
        if (msg.sender != _s.vault) revert StrategyManager__NotVault(msg.sender);
        _;
    }

    // ------------------------------------------------------------------ constructor

    /// @param poolManager_ The v4 PoolManager.
    /// @param hook_ The CuratedHook of the pool; also the source of the oracle, `maxOracleAge` and the RiskEngine.
    /// @param usdc_ USDC (token1; native ETH is token0).
    /// @param admin DEFAULT_ADMIN_ROLE holder (the deploy script, handed over to the timelock).
    /// @param config Initial range config, bounds-checked like `setRangeConfig`.
    constructor(IPoolManager poolManager_, ICuratedHook hook_, IERC20 usdc_, address admin, RangeConfig memory config) {
        if (
            address(poolManager_) == address(0) || address(hook_) == address(0) || address(usdc_) == address(0)
                || admin == address(0)
        ) revert StrategyManager__ParameterOutOfBounds();
        poolManager = poolManager_;
        _hook = hook_;
        usdc = usdc_;
        poolId = _key().toId();
        _checkRangeConfig(config);
        _s.rangeConfig = config;
        // forge-lint: disable-next-line(unsafe-typecast) — constant 300 fits uint32.
        _s.minRecentreInterval = uint32(DEFAULT_MIN_RECENTRE_INTERVAL);
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        emit RangeConfigSet(config);
        emit MinRecentreIntervalSet(DEFAULT_MIN_RECENTRE_INTERVAL);
    }

    /// @notice Accepts native ETH from the PoolManager (`take` on removals) and the swap adapter (USDC → ETH) only.
    receive() external payable {
        if (msg.sender != address(poolManager) && msg.sender != address(_s.swapAdapter)) {
            revert StrategyManager__UnexpectedEth(msg.sender);
        }
    }

    // ================================================================== views

    /// @inheritdoc IStrategyManager
    function hook() external view returns (address) {
        return address(_hook);
    }

    /// @inheritdoc IStrategyManager
    function vault() external view returns (address) {
        return _s.vault;
    }

    /// @inheritdoc IStrategyManager
    /// @dev currency0 = native ETH, currency1 = USDC, dynamic fee, tickSpacing 60, hooks = the hook.
    function poolKey() external view returns (PoolKey memory) {
        return _key();
    }

    /// @inheritdoc IStrategyManager
    function activePosition() external view returns (Position memory) {
        return _s.position;
    }

    /// @inheritdoc IStrategyManager
    function rangeConfig() external view returns (RangeConfig memory) {
        return _s.rangeConfig;
    }

    /// @inheritdoc IStrategyManager
    function swapAdapter() external view returns (ISwapAdapter) {
        return _s.swapAdapter;
    }

    /// @notice Minimum seconds between re-centres; the time of the last re-centre (0: none); the edge-dwell timer
    ///         start (0: not running). Contract-local views (E2).
    function minRecentreInterval() external view returns (uint256) {
        return _s.minRecentreInterval;
    }

    function lastRecentre() external view returns (uint256) {
        return _s.lastRecentre;
    }

    function edgeDwellSince() external view returns (uint256) {
        return _s.edgeSince;
    }

    /// @inheritdoc IStrategyManager
    /// @dev The views from `lendingAdapter` to `marginReturned` return their v1 defaults (unset / false / 0) until the
    ///      task that adds the state lands (E4 fallback/pull/exit, E6 margin); lending stays off in v1.

    /// @inheritdoc IStrategyManager
    function lendingAdapter() external pure returns (ILendingAdapter) {
        return ILendingAdapter(address(0));
    }

    /// @inheritdoc IStrategyManager
    function lendingEnabled() external pure returns (bool) {
        return false;
    }

    /// @inheritdoc IStrategyManager
    function fallbackActive() external pure returns (bool) {
        return false;
    }

    /// @inheritdoc IStrategyManager
    function isPulled() external pure returns (bool) {
        return false;
    }

    /// @inheritdoc IStrategyManager
    function idleUsdc() external view returns (uint256) {
        return _s.idleUsdc;
    }

    /// @inheritdoc IStrategyManager
    function idleEth() external view returns (uint256) {
        return _s.idleEth;
    }

    /// @inheritdoc IStrategyManager
    function exitMode() external pure returns (bool) {
        return false;
    }

    /// @inheritdoc IStrategyManager
    function venueDepositAddress() external pure returns (address) {
        return address(0);
    }

    /// @inheritdoc IStrategyManager
    function maxMarginTransferUsdc() external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IStrategyManager
    function marginSent() external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IStrategyManager
    function marginReturned() external pure returns (uint256) {
        return 0;
    }

    /// @notice Fees the PoolManager owes the active position now (ETH wei, USDC 1e6), counted in `nav().positionValue`.
    ///         Equal to what the next add or remove collects. Contract-local view (not in IStrategyManager).
    function uncollectedFees() external view returns (uint256 fees0, uint256 fees1) {
        return _uncollectedFees(_s.position);
    }

    /// @inheritdoc IStrategyManager
    function nav() public view returns (NavBreakdown memory breakdown) {
        OracleState memory o = _checkedOracle();
        _checkPoolOracleDeviation(o);
        return _navAt(o.price, o.sqrtPriceX96.toUint160());
    }

    /// @inheritdoc IStrategyManager
    function totalNav() external view returns (uint256) {
        return nav().total;
    }

    /// @inheritdoc IStrategyManager
    /// @dev At the oracle price (manipulation-resistant; the pool price only enters through the add guard). Reason 1:
    ///      outside the active band; reason 2: in the edge zone (`edgeBufferBps`) with the `pokeEdge` timer started
    ///      ≥ `edgeDwell` ago (immediately when `edgeDwell` = 0). No active position → (false, 0). Reverts like NAV on
    ///      a stale or held oracle.
    function shouldRecentre() external view returns (bool needed, uint8 reason) {
        return RecentreLib.shouldRecentre(_s, _checkedOracle().sqrtPriceX96);
    }

    /// @inheritdoc IStrategyManager
    /// @dev [floor(tick(P·(1 − widthBelow))), ceil(tick(P·(1 + widthAbove)))] at the oracle price, aligned to the
    ///      tick spacing; never narrower than configured. Reverts like NAV on a stale or held oracle.
    function targetRange() external view returns (int24 tickLower, int24 tickUpper) {
        return _targetRangeAt(_checkedOracle().sqrtPriceX96);
    }

    // ================================================================== keeper (later tasks)

    /// @inheritdoc IStrategyManager
    /// @dev E2, Method A. KEEPER_ROLE, `nonReentrant`. Checks: deadline (T5); `minRecentreInterval` since the last
    ///      re-centre, else `StrategyManager__RecentreTooSoon(nextAllowed)`; `shouldRecentre()`, else
    ///      `StrategyManager__RecentreNotNeeded`. Then:
    ///      1. remove all liquidity (principal + collected fees go idle);
    ///      2. swap only the removed capital to the ETH/USDC split of `targetRange()` through the swap adapter (min out =
    ///         max(`params.minAmountOut`, oracle value × (1 − `maxSlippageBps`)), output by balance difference);
    ///      3. in one unlock: reprice the empty pool to the signed oracle sqrtPrice (option (a), see the contract
    ///         NatSpec) and add the largest L the amounts fund at `targetRange()`; the deviation guard is checked again
    ///         after the add. Dust stays idle; the idle buffer is never used (E7 tops it up).
    ///      Emits `Recentred` then `HedgeIntentRaised` (every time; the RiskEngine decides whether to act) and clears
    ///      the edge-dwell timer. Idle deployment above the buffer target is E7 (`deployIdle`).
    function recentre(RecentreParams calldata params) external nonReentrant onlyRole(Roles.KEEPER_ROLE) {
        // forge-lint: disable-next-line(block-timestamp) — deadline in seconds (T5).
        if (block.timestamp > params.deadline) revert StrategyManager__DeadlineExpired();
        uint256 last = _s.lastRecentre;
        uint256 next = last + _s.minRecentreInterval;
        // forge-lint: disable-next-line(block-timestamp) — interval in minutes.
        if (last != 0 && block.timestamp < next) revert StrategyManager__RecentreTooSoon(next);
        OracleState memory o = _checkedOracle();
        // forge-lint: disable-next-line(unused-return) — the reason code is for keepers and monitoring only.
        (bool needed,) = RecentreLib.shouldRecentre(_s, o.sqrtPriceX96);
        if (!needed) revert StrategyManager__RecentreNotNeeded();
        if (_s.rangeConfig.method != RECENTRE_METHOD_A) revert StrategyManager__NotImplemented();

        Position memory old = _s.position;
        // forge-lint: disable-next-line(unsafe-typecast) — block.timestamp fits uint64.
        _s.lastRecentre = uint64(block.timestamp);
        // Library calls below are DELEGATECALLs into our own linked code; external calls (PoolManager, adapter) run
        // under nonReentrant and KEEPER_ROLE, and the PoolManager callback only accepts our own unlock.
        // forge-lint: disable-next-line(reentrancy-no-eth)
        RecentreLib.resetEdge(_s, o.sqrtPriceX96);
        BalanceDelta removed = _removeLiquidity(old.liquidity);
        (int24 tickLower, int24 tickUpper) = _targetRangeAt(o.sqrtPriceX96);
        // forge-lint: disable-next-item(reentrancy-no-eth)
        (uint256 swapIn, uint256 swapOut, uint256 ethAfter, uint256 usdcAfter) = RecentreLib.rebalance(
            _s,
            usdc,
            o,
            tickLower,
            tickUpper,
            int256(removed.amount0()).toUint256(),
            int256(removed.amount1()).toUint256(),
            params.minAmountOut,
            params.swapData
        );
        uint160 sqrtP = o.sqrtPriceX96.toUint160();
        uint128 liquidity = StrategyMath.liquidityFor(sqrtP, tickLower, tickUpper, ethAfter, usdcAfter);
        _addLiquidityRepriced(tickLower, tickUpper, liquidity, o);
        // forge-lint: disable-next-item(reentrancy-events) — nonReentrant keeper call; the event reports this call.
        emit Recentred(
            old.tickLower, old.tickUpper, tickLower, tickUpper, liquidity, RECENTRE_METHOD_A, swapIn, swapOut
        );
        RecentreLib.raiseHedgeIntent(_hook, sqrtP);
    }

    /// @inheritdoc IStrategyManager
    /// @dev Permissionless, state only: starts the edge-dwell timer (`EdgeDwellStarted`) when the oracle price is in the
    ///      edge zone or out of band and no timer runs; clears it (`EdgeDwellCleared`) when the price is back in the
    ///      interior. Granularity is the keeper's poll: a brief exit and return between pokes doesn't reset the timer.
    ///      Reverts like NAV on a stale or held oracle.
    function pokeEdge() external {
        RecentreLib.pokeEdge(_s, _checkedOracle().sqrtPriceX96);
    }

    /// @inheritdoc IStrategyManager
    /// @dev E7.
    function deployIdle(RecentreParams calldata) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E5/E7.
    function reducePosition(uint256, RecentreParams calldata) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E4 (with the minimum interval between pulls).
    function pull() external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E4.
    function restore(RecentreParams calldata) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E6.
    function sendMarginToVenue(uint256) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E6.
    function returnMarginFromVenue(uint256) external pure {
        revert StrategyManager__NotImplemented();
    }

    // ================================================================== vault

    /// @inheritdoc IStrategyManager
    /// @dev The vault transfers the USDC first (sequences S5); this reverts if the unaccounted USDC balance is short.
    ///      `nonReentrant` (shared lock with the keeper paths): a deposit routed through the vault while a keeper swap is
    ///      in flight (e.g. by a malicious swap adapter) would otherwise be counted twice, once here and once in the
    ///      swap's balance difference.
    function onDeposit(uint256 assets) external nonReentrant onlyVault {
        uint256 unaccounted = usdc.balanceOf(address(this)) - _s.idleUsdc;
        if (assets > unaccounted) revert StrategyManager__DepositNotReceived(assets, unaccounted);
        _s.idleUsdc += assets;
        emit DepositReceived(assets);
    }

    /// @inheritdoc IStrategyManager
    /// @dev `nonReentrant`: no withdrawal can be paid from inside a keeper swap (balance-difference measurement).
    function payWithdrawal(address to, uint256 assets) external nonReentrant onlyVault {
        uint256 available = _s.idleUsdc;
        if (assets > available) revert StrategyManager__InsufficientIdleUsdc(assets, available);
        _s.idleUsdc = available - assets;
        usdc.safeTransfer(to, assets);
        emit WithdrawalPaid(to, assets);
    }

    // ================================================================== PoolManager

    /// @notice v4 unlock callback: the strategy's only path to `modifyLiquidity`.
    /// @dev Only the PoolManager, and only inside an unlock this contract started (`_unlocking`, transient).
    ///      Data: (tickLower, tickUpper, liquidityDelta, repriceTo). `repriceTo` ≠ 0 (re-centre adds into the empty
    ///      pool only) first moves the pool price there with a zero-liquidity price-limit swap. Settles what the
    ///      strategy owes from idle balances and takes what it is owed (principal plus collected fees) into idle
    ///      balances. Returns the modifyLiquidity caller delta.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert StrategyManager__NotPoolManager(msg.sender);
        if (!_unlocking) revert StrategyManager__UnexpectedUnlock();
        (int24 tickLower, int24 tickUpper, int256 liquidityDelta, uint160 repriceTo) =
            abi.decode(data, (int24, int24, int256, uint160));
        BalanceDelta swapDelta;
        if (repriceTo != 0) swapDelta = _repriceEmptyPool(repriceTo);
        // forge-lint: disable-next-item(unused-return) — feesAccrued is already inside the caller delta.
        (BalanceDelta delta,) = poolManager.modifyLiquidity(
            _key(),
            ModifyLiquidityParams({
                tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: liquidityDelta, salt: POSITION_SALT
            }),
            ""
        );
        // forge-lint: disable-next-line(uninitialized-local) — swapDelta is zero unless a reprice ran.
        int128 net0 = delta.amount0() + swapDelta.amount0();
        int128 net1 = delta.amount1() + swapDelta.amount1();
        // Effects before interactions: both idle balances are booked before any settle / take.
        _bookIdle(net0, net1);
        _settleOrTake(net0, net1);
        return abi.encode(delta);
    }

    // ================================================================== governance

    /// @notice One-time vault binding (deploy order: deploy → initialize → bind → assert → renounce). Admin only;
    ///         reverts on a second call, on address(0) and on an address without code.
    // forge-lint: disable-next-line(missing-zero-check) — `vault_.code.length == 0` rejects address(0).
    function bindVault(address vault_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_s.vault != address(0)) revert StrategyManager__VaultAlreadyBound();
        if (vault_.code.length == 0) revert StrategyManager__ParameterOutOfBounds();
        // forge-lint: disable-next-line(missing-events-access-control) — VaultBound is emitted on the next line.
        _s.vault = vault_;
        emit VaultBound(vault_);
    }

    /// @inheritdoc IStrategyManager
    /// @dev Bounds: widths in [100, 2000] bps each; `edgeBufferBps` ≤ half the narrower width; `edgeDwell` ≤ 1 h;
    ///      method A or B (B: `recentre` reverts `NotImplemented`); `maxSlippageBps` in [5, 200];
    ///      `maxPoolOracleDeviationBps` in [50, 500]. All provisional until I3.
    function setRangeConfig(RangeConfig calldata config) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _checkRangeConfig(config);
        _s.rangeConfig = config;
        emit RangeConfigSet(config);
    }

    /// @inheritdoc IStrategyManager
    function revokeKeeper(address keeper) external onlyRole(Roles.GUARDIAN_ROLE) {
        _revokeRole(Roles.KEEPER_ROLE, keeper);
    }

    /// @inheritdoc IStrategyManager
    /// @dev E4.
    function setFallbackActive(bool) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E4.
    function setExitMode(bool) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E6.
    function setVenueDepositAddress(address) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev E6.
    function setMaxMarginTransfer(uint256) external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev Timelock. A non-zero address with code; emits `SwapAdapterSet`.
    function setSwapAdapter(ISwapAdapter adapter) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(adapter).code.length == 0) revert StrategyManager__ParameterOutOfBounds();
        _s.swapAdapter = adapter;
        emit SwapAdapterSet(address(adapter));
    }

    /// @notice Timelock: minimum seconds between re-centres, in [60 s, 1 h] (provisional until I3). Contract-local.
    function setMinRecentreInterval(uint256 interval) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (interval < MIN_MIN_RECENTRE_INTERVAL || interval > MAX_MIN_RECENTRE_INTERVAL) {
            revert StrategyManager__ParameterOutOfBounds();
        }
        // forge-lint: disable-next-line(unsafe-typecast) — bounded to ≤ 3600 above.
        _s.minRecentreInterval = uint32(interval);
        emit MinRecentreIntervalSet(interval);
    }

    /// @inheritdoc IStrategyManager
    /// @dev Lending is off in v1.
    function setLendingAdapter(ILendingAdapter, bool) external pure {
        revert StrategyManager__NotImplemented();
    }

    // ================================================================== internal: liquidity

    /// @dev Adds `liquidity` on [tickLower, tickUpper], the single active range (any range while none is active).
    ///      Runs the oracle checks and the pool-vs-oracle guard first (T25). Pays from idle balances. Pushes the new
    ///      position to the RiskEngine. The only add path: E2/E4/E7 call this.
    function _addLiquidity(int24 tickLower, int24 tickUpper, uint128 liquidity) internal returns (BalanceDelta delta) {
        if (liquidity == 0) revert StrategyManager__InvalidLiquidity(liquidity);
        Position memory p = _s.position;
        if (
            tickLower >= tickUpper || tickLower < TickMath.MIN_TICK || tickUpper > TickMath.MAX_TICK
                || (p.liquidity != 0 && (tickLower != p.tickLower || tickUpper != p.tickUpper))
        ) revert StrategyManager__InvalidRange(tickLower, tickUpper);
        OracleState memory o = _checkedOracle();
        _checkPoolOracleDeviation(o);
        _s.position = Position({
            tickLower: tickLower, tickUpper: tickUpper, liquidity: p.liquidity + liquidity, salt: POSITION_SALT
        }); // effects before the PoolManager interaction
        delta = _modify(tickLower, tickUpper, int256(uint256(liquidity)), 0);
        _pushPosition();
    }

    /// @dev Re-centre add into the EMPTY pool (option (a), owner 2026-12-04): same range checks; `o` is the checked
    ///      oracle state (fresh, not held) of this keeper call. Inside the unlock the pool is first repriced to the
    ///      signed oracle sqrtPrice, then the add runs; the deviation guard is checked again afterwards, so the add
    ///      target is the signed oracle price (T25).
    function _addLiquidityRepriced(int24 tickLower, int24 tickUpper, uint128 liquidity, OracleState memory o)
        internal
        returns (BalanceDelta delta)
    {
        if (liquidity == 0) revert StrategyManager__InvalidLiquidity(liquidity);
        if (
            _s.position.liquidity != 0 || tickLower >= tickUpper || tickLower < TickMath.MIN_TICK
                || tickUpper > TickMath.MAX_TICK
        ) revert StrategyManager__InvalidRange(tickLower, tickUpper);
        // Written after recentre's earlier remove / swap calls (recentre is nonReentrant and KEEPER_ROLE; the vault
        // entry points share the lock) and before this add's own PoolManager call (effects before the interaction).
        // slither-disable-next-line reentrancy-no-eth
        _s.position = Position({tickLower: tickLower, tickUpper: tickUpper, liquidity: liquidity, salt: POSITION_SALT});
        delta = _modify(tickLower, tickUpper, int256(uint256(liquidity)), o.sqrtPriceX96.toUint160());
        _checkPoolOracleDeviation(o);
        _pushPosition();
    }

    /// @dev Removes `liquidity` from the active range into idle balances (principal plus collected fees). Not
    ///      guarded by the oracle: removals must always work (pull, exit). Pushes the new position to the RiskEngine.
    function _removeLiquidity(uint128 liquidity) internal returns (BalanceDelta delta) {
        Position memory p = _s.position;
        if (liquidity == 0 || liquidity > p.liquidity) revert StrategyManager__InvalidLiquidity(liquidity);
        (int24 tickLower, int24 tickUpper) = (p.tickLower, p.tickUpper);
        p.liquidity -= liquidity;
        if (p.liquidity == 0) {
            p.tickLower = 0;
            p.tickUpper = 0;
            p.salt = bytes32(0);
        }
        _s.position = p; // effects before the PoolManager interaction
        delta = _modify(tickLower, tickUpper, -int256(uint256(liquidity)), 0);
        _pushPosition();
    }

    function _modify(int24 tickLower, int24 tickUpper, int256 liquidityDelta, uint160 repriceTo)
        internal
        returns (BalanceDelta)
    {
        _unlocking = true;
        // forge-lint: disable-next-line(reentrancy-no-eth) — the callback accepts only our own unlock (`_unlocking`).
        bytes memory result = poolManager.unlock(abi.encode(tickLower, tickUpper, liquidityDelta, repriceTo));
        _unlocking = false;
        return abi.decode(result, (BalanceDelta));
    }

    /// @dev Zero-liquidity price-limit swap to `target` (exact input 1 wei): moves the empty pool's price at no cost.
    ///      With liquidity in the way it would move at most 1 wei of value and stop short of `target`; the guard after
    ///      the add then rejects it. Skipped when the pool is already there.
    function _repriceEmptyPool(uint160 target) internal returns (BalanceDelta) {
        (uint160 current,,,) = poolManager.getSlot0(poolId);
        if (current == target) return BalanceDelta.wrap(0);
        return poolManager.swap(
            _key(), SwapParams({zeroForOne: target < current, amountSpecified: -1, sqrtPriceLimitX96: target}), ""
        );
    }

    function _targetRangeAt(uint256 sqrtP) internal view returns (int24, int24) {
        return
            StrategyMath.targetRangeAt(sqrtP, _s.rangeConfig.widthBelowBps, _s.rangeConfig.widthAboveBps, TICK_SPACING);
    }

    /// @dev Books the unlock's net deltas into the idle balances (ETH = currency0, USDC = currency1): owed amounts come
    ///      out of idle (reverting `InsufficientIdle*` when short), received amounts go in. Runs before any settle /
    ///      take, so no ETH or token leaves before the books are final. The calls before it are the PoolManager's own
    ///      `swap` (reprice) and `modifyLiquidity` inside the unlock this contract started (`_unlocking`); their only
    ///      callee outside the PoolManager is the CuratedHook (registered, immutable), and the vault entry points are
    ///      `nonReentrant` with the keeper paths.
    function _bookIdle(int128 net0, int128 net1) internal {
        uint256 idleEth_ = _s.idleEth;
        uint256 idleUsdc_ = _s.idleUsdc;
        if (net0 < 0) {
            uint256 owed = (-int256(net0)).toUint256();
            if (owed > idleEth_) revert StrategyManager__InsufficientIdleEth(owed, idleEth_);
            idleEth_ -= owed;
        } else {
            idleEth_ += int256(net0).toUint256();
        }
        if (net1 < 0) {
            uint256 owed = (-int256(net1)).toUint256();
            if (owed > idleUsdc_) revert StrategyManager__InsufficientIdleUsdc(owed, idleUsdc_);
            idleUsdc_ -= owed;
        } else {
            idleUsdc_ += int256(net1).toUint256();
        }
        // idleEth shares the struct with `vault` but isn't used for access control; RiskEngine.setPosition reports it.
        // forge-lint: disable-next-line(missing-events-access-control)
        _s.idleEth = idleEth_;
        _s.idleUsdc = idleUsdc_;
    }

    /// @dev Pays what the unlock owes and takes what it is owed, after `_bookIdle`. Interactions only.
    function _settleOrTake(int128 net0, int128 net1) internal {
        if (net0 < 0) {
            poolManager.settle{value: (-int256(net0)).toUint256()}();
        } else if (net0 > 0) {
            poolManager.take(Currency.wrap(address(0)), address(this), int256(net0).toUint256());
        }
        Currency currency = Currency.wrap(address(usdc));
        if (net1 < 0) {
            uint256 owed = (-int256(net1)).toUint256();
            poolManager.sync(currency);
            usdc.safeTransfer(address(poolManager), owed);
            // forge-lint: disable-next-line(unused-return) — the settled amount equals `owed`, transferred above.
            poolManager.settle();
        } else if (net1 > 0) {
            poolManager.take(currency, address(this), int256(net1).toUint256());
        }
    }

    /// @dev RiskEngine.setPosition (only the StrategyManager), read from the hook so a timelock swap is followed.
    function _pushPosition() internal {
        IRiskEngine risk = _hook.riskEngine();
        // forge-lint: disable-next-line(reentrancy-no-eth) — the hook's RiskEngine (timelock-set), after all effects.
        if (address(risk) != address(0)) risk.setPosition(_s.position, _s.idleEth);
    }

    // ================================================================== internal: NAV and guards

    /// @dev The hook's oracle state, checked: a valid price (non-zero price, timestamp and sqrtPriceX96), age within
    ///      the hook's `maxOracleAge`, and no held update. Reverts `StrategyManager__OracleStale()` otherwise. A failing
    ///      hook or oracle call reverts too (fail-closed).
    function _checkedOracle() internal view returns (OracleState memory o) {
        uint256 maxAge = _hook.config().maxOracleAge;
        IPriceOracle oracle = _hook.oracle();
        o = oracle.read();
        if (
            o.price == 0 || o.timestamp == 0 || o.sqrtPriceX96 < TickMath.MIN_SQRT_PRICE
                || o.sqrtPriceX96 >= TickMath.MAX_SQRT_PRICE
        ) revert StrategyManager__OracleStale();
        // forge-lint: disable-next-line(block-timestamp) — oracle age in whole seconds (ARCHITECTURE §5, §9).
        if (block.timestamp > o.timestamp && block.timestamp - o.timestamp > maxAge) {
            revert StrategyManager__OracleStale();
        }
        // TEMPORARY (A4): IPriceOracle.heldSince() after the re-tag.
        if (IHeldOracle(address(oracle)).heldSince() != 0) revert StrategyManager__OracleStale();
    }

    /// @dev Reverts `StrategyManager__PoolOracleDeviation(poolPrice, oraclePrice, bound)` (prices USDC per ETH,
    ///      1e18) if |P_pool − P_oracle| / P_oracle, in bps rounded up, exceeds `maxPoolOracleDeviationBps`.
    function _checkPoolOracleDeviation(OracleState memory o) internal view {
        (uint160 sqrtPool,,,) = poolManager.getSlot0(poolId);
        uint256 bound = _s.rangeConfig.maxPoolOracleDeviationBps;
        if (_deviationBps(sqrtPool, o.sqrtPriceX96) > bound) {
            revert StrategyManager__PoolOracleDeviation(LPMath.priceWadFromSqrtPriceX96(sqrtPool), o.price, bound);
        }
    }

    /// @dev |(sp/so)² − 1| in bps, rounded up, overflow-free (saturates at max for a ratio ≥ 1e18). s = |sp − so|/so
    ///      (WAD, up); (sp/so)² − 1 = s(2 + s) above, 1 − (sp/so)² = s(2 − s) below. An uninitialized pool
    ///      (sp = 0) gives 10,000 bps. Same formula as the hook's POOL_ORACLE_DEVIATION alert.
    function _deviationBps(uint160 sqrtPool, uint256 sqrtOracle) internal pure returns (uint256) {
        return StrategyMath.deviationBps(sqrtPool, sqrtOracle);
    }

    /// @dev NAV at oracle `price` (USDC per ETH, 1e18) and `sqrtPriceX96` (the same price, pool orientation), all in
    ///      USDC (1e6), rounded down: position principal from `LPMath.amountsRaw` at the oracle sqrt price plus the
    ///      uncollected fees (`_uncollectedFees`), ETH valued at `price`. hedgeEquity, marginInTransit and accruedCosts
    ///      are 0 until E6.
    function _navAt(uint256 price, uint160 sqrtPriceX96) internal view returns (NavBreakdown memory b) {
        Position memory p = _s.position;
        if (p.liquidity != 0) {
            (uint256 fees0, uint256 fees1) = _uncollectedFees(p);
            b.positionValue =
                StrategyMath.positionValue(price, sqrtPriceX96, p.tickLower, p.tickUpper, p.liquidity, fees0, fees1);
        }
        b.idleUsdc = _s.idleUsdc;
        b.idleEthValue = Math.mulDiv(_s.idleEth, price, ETH_VALUE_DIVISOR);
        b.total = b.positionValue + b.idleUsdc + b.idleEthValue;
    }

    /// @dev Fees the PoolManager owes the active position now (ETH wei, USDC 1e6), exactly as v4 `Position.update`
    ///      computes them on the next modify: (feeGrowthInside − feeGrowthInsideLast) × L / 2¹²⁸, wrapping subtraction.
    function _uncollectedFees(Position memory p) internal view returns (uint256 fees0, uint256 fees1) {
        if (p.liquidity == 0) return (0, 0);
        (uint256 inside0, uint256 inside1) = poolManager.getFeeGrowthInside(poolId, p.tickLower, p.tickUpper);
        (, uint256 last0, uint256 last1) =
            poolManager.getPositionInfo(poolId, address(this), p.tickLower, p.tickUpper, POSITION_SALT);
        unchecked {
            fees0 = FullMath.mulDiv(inside0 - last0, p.liquidity, FixedPoint128.Q128);
            fees1 = FullMath.mulDiv(inside1 - last1, p.liquidity, FixedPoint128.Q128);
        }
    }

    function _checkRangeConfig(RangeConfig memory c) internal pure {
        if (
            c.widthBelowBps < MIN_WIDTH_BPS || c.widthBelowBps > MAX_WIDTH_BPS || c.widthAboveBps < MIN_WIDTH_BPS
                || c.widthAboveBps > MAX_WIDTH_BPS || c.edgeBufferBps > Math.min(c.widthBelowBps, c.widthAboveBps) / 2
                || c.edgeDwell > MAX_EDGE_DWELL || (c.method != RECENTRE_METHOD_A && c.method != RECENTRE_METHOD_B)
                || c.maxSlippageBps < MIN_SLIPPAGE_BPS || c.maxSlippageBps > MAX_SLIPPAGE_BPS
                || c.maxPoolOracleDeviationBps < MIN_POOL_ORACLE_DEVIATION_BPS
                || c.maxPoolOracleDeviationBps > MAX_POOL_ORACLE_DEVIATION_BPS
        ) revert StrategyManager__ParameterOutOfBounds();
    }

    function _key() internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(usdc)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(_hook))
        });
    }
}
