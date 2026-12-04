// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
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
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {
    HedgeIntent,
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
import {ICuratedVault} from "./interfaces/ICuratedVault.sol";
import {ILendingAdapter} from "./interfaces/ILendingAdapter.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {IRiskEngine} from "./interfaces/IRiskEngine.sol";
import {IStrategyManager} from "./interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "./interfaces/ISwapAdapter.sol";
import {Roles} from "./interfaces/Roles.sol";
import {LPMath} from "./libraries/LPMath.sol";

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
///      vault binding and the vault's `onDeposit` / `payWithdrawal`. Functions owned by later tasks revert
///      `StrategyManager__NotImplemented()` until their task lands (listed in changes/E1.md):
///      E2 `recentre`, `pokeEdge`, `shouldRecentre`, `targetRange`, `setSwapAdapter`; E2/E7 `deployIdle`;
///      E4 `pull`, `restore`, `setFallbackActive`, `setExitMode`; E5/E7 `reducePosition`;
///      E6 `sendMarginToVenue`, `returnMarginFromVenue`, `setVenueDepositAddress`, `setMaxMarginTransfer`;
///      `setLendingAdapter` (off in v1). The minimum intervals between re-centres and between pulls land with E2 and
///      E4. NAV terms from later tasks are 0 here: `hedgeEquity`, `marginInTransit` (E6), `accruedCosts`.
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
    /// @notice Bounds on each band width (`widthBelowBps`, `widthAboveBps`); the default shape is 460 / 430.
    ///         The width, edge-dwell and slippage bounds are provisional until E2, which proposes final values from the
    ///         backtest (owner, 2026-12-03).
    uint256 public constant MIN_WIDTH_BPS = 50;
    uint256 public constant MAX_WIDTH_BPS = 5000;
    /// @notice `edgeDwell` (T_edge) at most one day.
    uint256 public constant MAX_EDGE_DWELL = 1 days;
    /// @notice Bounds on the external-swap slippage bound.
    uint256 public constant MIN_SLIPPAGE_BPS = 1;
    uint256 public constant MAX_SLIPPAGE_BPS = 500;

    uint256 internal constant BPS = 10_000;
    /// @notice Buffer target used when no vault is bound (ARCHITECTURE §9: 15 % of NAV).
    uint256 public constant DEFAULT_BUFFER_TARGET_BPS = 1500;
    /// @dev Reference liquidity for the ETH/USDC split of a range (precision only).
    uint128 internal constant SPLIT_REF_LIQUIDITY = 1e24;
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
    /// @notice Native ETH from anyone but the PoolManager or the swap adapter.
    error StrategyManager__UnexpectedEth(address sender);
    /// @notice `deployIdle` with no idle USDC above the buffer target.
    error StrategyManager__NothingToDeploy(uint256 idleUsdc, uint256 bufferTarget);
    /// @notice A swap is needed but no swap adapter is set.
    error StrategyManager__SwapAdapterNotSet();
    /// @notice `deployIdle` into an active band the oracle price has left: re-centre first.
    error StrategyManager__RecentreFirst();

    // ------------------------------------------------------------------ events (contract-local)

    /// @notice One-time vault binding.
    event VaultBound(address indexed vault);

    // ------------------------------------------------------------------ immutables

    IPoolManager public immutable poolManager;
    ICuratedHook internal immutable _hook;
    IERC20 public immutable usdc;
    PoolId public immutable poolId;

    // ------------------------------------------------------------------ storage

    address internal _vault;
    ISwapAdapter internal _swapAdapter;
    Position internal _position;
    RangeConfig internal _rangeConfig;
    uint256 internal _idleEth;
    uint256 internal _idleUsdc;

    /// @dev Set for the duration of an unlock this contract started; `unlockCallback` requires it.
    bool internal transient _unlocking;

    // ------------------------------------------------------------------ modifiers

    modifier onlyVault() {
        if (msg.sender != _vault) revert StrategyManager__NotVault(msg.sender);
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
        _rangeConfig = config;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        emit RangeConfigSet(config);
    }

    /// @notice Accepts native ETH from the PoolManager only (`take` on removals).
    receive() external payable {
        if (msg.sender != address(poolManager) && msg.sender != address(_swapAdapter)) {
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
        return _vault;
    }

    /// @inheritdoc IStrategyManager
    /// @dev currency0 = native ETH, currency1 = USDC, dynamic fee, tickSpacing 60, hooks = the hook.
    function poolKey() external view returns (PoolKey memory) {
        return _key();
    }

    /// @inheritdoc IStrategyManager
    function activePosition() external view returns (Position memory) {
        return _position;
    }

    /// @inheritdoc IStrategyManager
    function rangeConfig() external view returns (RangeConfig memory) {
        return _rangeConfig;
    }

    /// @inheritdoc IStrategyManager
    /// @dev The views from `swapAdapter` to `marginReturned` return their v1 defaults (unset / false / 0) until the
    ///      task that adds the state lands (E2 adapter, E4 fallback/pull/exit, E6 margin); lending stays off in v1.
    function swapAdapter() external view returns (ISwapAdapter) {
        return _swapAdapter;
    }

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
        return _idleUsdc;
    }

    /// @inheritdoc IStrategyManager
    function idleEth() external view returns (uint256) {
        return _idleEth;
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
        return _uncollectedFees(_position);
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
    /// @dev DEMO (E2-lite): reason 1 only (the oracle price is at or outside the active band); edge dwell (reason 2)
    ///      comes with the full E2. No active position → (false, 0). Reverts like NAV on a stale or held oracle.
    function shouldRecentre() public view returns (bool needed, uint8 reason) {
        Position memory p = _position;
        if (p.liquidity == 0) return (false, 0);
        uint256 s = _checkedOracle().sqrtPriceX96;
        if (s <= TickMath.getSqrtPriceAtTick(p.tickLower) || s >= TickMath.getSqrtPriceAtTick(p.tickUpper)) {
            return (true, 1);
        }
        return (false, 0);
    }

    /// @inheritdoc IStrategyManager
    /// @dev [floor(tick(P·(1 − widthBelow))), ceil(tick(P·(1 + widthAbove)))] at the oracle price, aligned to the tick
    ///      spacing. √ factors are WAD; the band is at least as wide as configured.
    function targetRange() public view returns (int24 tickLower, int24 tickUpper) {
        return _targetRangeAt(_checkedOracle().sqrtPriceX96);
    }

    // ================================================================== keeper (later tasks)

    /// @inheritdoc IStrategyManager
    /// @dev DEMO (E2-lite; minimum interval and edge dwell come with the full E2). KEEPER_ROLE. Removes all liquidity,
    ///      swaps the imbalance of the removed capital through the swap adapter (min out = max(params.minAmountOut,
    ///      oracle value × (1 − maxSlippageBps))), then in ONE unlock reprices the now-empty pool to the oracle
    ///      sqrtPrice with a zero-liquidity price-limit swap (exact input 1 wei, no value moves; option (a), demo-
    ///      approved, owner confirms) and re-adds the largest L at `targetRange()`. Idle capital (the buffer) is untouched.
    function recentre(RecentreParams calldata params) external onlyRole(Roles.KEEPER_ROLE) nonReentrant {
        if (block.timestamp > params.deadline) revert StrategyManager__DeadlineExpired();
        (bool needed,) = shouldRecentre();
        if (!needed) revert StrategyManager__RecentreNotNeeded();
        Position memory old = _position;

        BalanceDelta removed = _removeLiquidity(old.liquidity);
        OracleState memory o = _checkedOracle();
        (int24 tickLower, int24 tickUpper) = _targetRangeAt(o.sqrtPriceX96);
        uint256 eth = int256(removed.amount0()).toUint256();
        uint256 usdcAmt = int256(removed.amount1()).toUint256();
        (uint256 swapIn, uint256 swapOut, uint256 ethAfter, uint256 usdcAfter) =
            _rebalance(o, tickLower, tickUpper, eth, usdcAmt, params);

        uint128 liquidity = _liquidityFor(o.sqrtPriceX96.toUint160(), tickLower, tickUpper, ethAfter, usdcAfter);
        _addLiquidityRepriced(tickLower, tickUpper, liquidity, o);
        emit Recentred(
            old.tickLower, old.tickUpper, tickLower, tickUpper, liquidity, RECENTRE_METHOD_A, swapIn, swapOut
        );
        _raiseHedgeIntent(o.sqrtPriceX96.toUint160());
    }

    /// @inheritdoc IStrategyManager
    /// @dev E2.
    function pokeEdge() external pure {
        revert StrategyManager__NotImplemented();
    }

    /// @inheritdoc IStrategyManager
    /// @dev DEMO (E2-lite / E7). KEEPER_ROLE. Deploys idle USDC above the buffer target (`bufferTargetBps()` of the
    ///      bound vault, or 1500 with no vault) × NAV: swaps the needed USDC → ETH through the adapter (oracle-bounded
    ///      min out), then adds the largest L into the active range (or `targetRange()` when none) via the guarded
    ///      `_addLiquidity`. Reverts `StrategyManager__RecentreFirst` if the active band has been left.
    function deployIdle(RecentreParams calldata params) external onlyRole(Roles.KEEPER_ROLE) nonReentrant {
        if (block.timestamp > params.deadline) revert StrategyManager__DeadlineExpired();
        uint256 target = nav().total * _bufferTargetBps() / BPS;
        uint256 idle = _idleUsdc;
        if (idle <= target) revert StrategyManager__NothingToDeploy(idle, target);
        (bool needed,) = shouldRecentre();
        if (needed) revert StrategyManager__RecentreFirst();
        uint256 usdcIn = idle - target;

        OracleState memory o = _checkedOracle();
        Position memory p = _position;
        (int24 tickLower, int24 tickUpper) =
            p.liquidity != 0 ? (p.tickLower, p.tickUpper) : _targetRangeAt(o.sqrtPriceX96);
        (,, uint256 ethAfter, uint256 usdcAfter) = _rebalance(o, tickLower, tickUpper, 0, usdcIn, params);
        uint256 ethBought = ethAfter;
        uint128 liquidity = _liquidityFor(o.sqrtPriceX96.toUint160(), tickLower, tickUpper, ethAfter, usdcAfter);
        if (liquidity == 0) revert StrategyManager__NothingToDeploy(idle, target);
        _addLiquidity(tickLower, tickUpper, liquidity);
        emit IdleDeployed(usdcIn, ethBought, liquidity);
        _raiseHedgeIntent(o.sqrtPriceX96.toUint160());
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
    function onDeposit(uint256 assets) external onlyVault {
        uint256 unaccounted = usdc.balanceOf(address(this)) - _idleUsdc;
        if (assets > unaccounted) revert StrategyManager__DepositNotReceived(assets, unaccounted);
        _idleUsdc += assets;
        emit DepositReceived(assets);
    }

    /// @inheritdoc IStrategyManager
    function payWithdrawal(address to, uint256 assets) external onlyVault {
        uint256 available = _idleUsdc;
        if (assets > available) revert StrategyManager__InsufficientIdleUsdc(assets, available);
        _idleUsdc = available - assets;
        usdc.safeTransfer(to, assets);
        emit WithdrawalPaid(to, assets);
    }

    // ================================================================== PoolManager

    /// @notice v4 unlock callback: the strategy's only path to `modifyLiquidity`.
    /// @dev Only the PoolManager, and only inside an unlock this contract started (`_unlocking`, transient).
    ///      Data: (tickLower, tickUpper, liquidityDelta). Settles what the strategy owes from idle balances and takes
    ///      what it is owed (principal plus collected fees) into idle balances. Returns the caller delta.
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
        _resolveEth(delta.amount0() + swapDelta.amount0());
        _resolveUsdc(delta.amount1() + swapDelta.amount1());
        return abi.encode(delta);
    }

    // ================================================================== governance

    /// @notice One-time vault binding (deploy order: deploy → initialize → bind → assert → renounce). Admin only;
    ///         reverts on a second call, on address(0) and on an address without code.
    // forge-lint: disable-next-line(missing-zero-check) — `vault_.code.length == 0` rejects address(0).
    function bindVault(address vault_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_vault != address(0)) revert StrategyManager__VaultAlreadyBound();
        if (vault_.code.length == 0) revert StrategyManager__ParameterOutOfBounds();
        _vault = vault_;
        emit VaultBound(vault_);
    }

    /// @inheritdoc IStrategyManager
    /// @dev Bounds: widths in [50, 5000] bps each; `edgeBufferBps` below both widths; `edgeDwell` ≤ 1 day; method
    ///      A or B; `maxSlippageBps` in [1, 500] (widths, dwell and slippage provisional until E2);
    ///      `maxPoolOracleDeviationBps` in [50, 500] (provisional until I3).
    function setRangeConfig(RangeConfig calldata config) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _checkRangeConfig(config);
        _rangeConfig = config;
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
    /// @dev Timelock. Non-zero address with code.
    function setSwapAdapter(ISwapAdapter adapter) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(adapter).code.length == 0) revert StrategyManager__ParameterOutOfBounds();
        _swapAdapter = adapter;
        emit SwapAdapterSet(address(adapter));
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
        Position memory p = _position;
        if (
            tickLower >= tickUpper || tickLower < TickMath.MIN_TICK || tickUpper > TickMath.MAX_TICK
                || (p.liquidity != 0 && (tickLower != p.tickLower || tickUpper != p.tickUpper))
        ) revert StrategyManager__InvalidRange(tickLower, tickUpper);
        OracleState memory o = _checkedOracle();
        _checkPoolOracleDeviation(o);
        _position = Position({
            tickLower: tickLower, tickUpper: tickUpper, liquidity: p.liquidity + liquidity, salt: POSITION_SALT
        }); // effects before the PoolManager interaction
        delta = _modify(tickLower, tickUpper, int256(uint256(liquidity)), 0);
        _pushPosition();
    }

    /// @dev Re-centre add (DEMO, option a): same range checks; the oracle must be fresh and not held; inside the unlock
    ///      the empty pool is first repriced to the oracle sqrtPrice, so the pool-vs-oracle guard holds by
    ///      construction (checked again after the add).
    function _addLiquidityRepriced(int24 tickLower, int24 tickUpper, uint128 liquidity, OracleState memory o)
        internal
        returns (BalanceDelta delta)
    {
        if (liquidity == 0) revert StrategyManager__InvalidLiquidity(liquidity);
        if (_position.liquidity != 0) revert StrategyManager__InvalidRange(tickLower, tickUpper);
        _position = Position({tickLower: tickLower, tickUpper: tickUpper, liquidity: liquidity, salt: POSITION_SALT});
        delta = _modify(tickLower, tickUpper, int256(uint256(liquidity)), o.sqrtPriceX96.toUint160());
        _checkPoolOracleDeviation(o);
        _pushPosition();
    }

    /// @dev Removes `liquidity` from the active range into idle balances (principal plus collected fees). Not
    ///      guarded by the oracle: removals must always work (pull, exit). Pushes the new position to the RiskEngine.
    function _removeLiquidity(uint128 liquidity) internal returns (BalanceDelta delta) {
        Position memory p = _position;
        if (liquidity == 0 || liquidity > p.liquidity) revert StrategyManager__InvalidLiquidity(liquidity);
        (int24 tickLower, int24 tickUpper) = (p.tickLower, p.tickUpper);
        p.liquidity -= liquidity;
        if (p.liquidity == 0) {
            p.tickLower = 0;
            p.tickUpper = 0;
            p.salt = bytes32(0);
        }
        _position = p; // effects before the PoolManager interaction
        delta = _modify(tickLower, tickUpper, -int256(uint256(liquidity)), 0);
        _pushPosition();
    }

    function _modify(int24 tickLower, int24 tickUpper, int256 liquidityDelta, uint160 repriceTo)
        internal
        returns (BalanceDelta)
    {
        _unlocking = true;
        bytes memory result = poolManager.unlock(abi.encode(tickLower, tickUpper, liquidityDelta, repriceTo));
        _unlocking = false;
        return abi.decode(result, (BalanceDelta));
    }

    function _resolveEth(int128 amount) internal {
        if (amount < 0) {
            uint256 owed = (-int256(amount)).toUint256();
            uint256 available = _idleEth;
            if (owed > available) revert StrategyManager__InsufficientIdleEth(owed, available);
            // forge-lint: disable-next-line(missing-events-arithmetic) — RiskEngine.setPosition emits idle ETH.
            _idleEth = available - owed;
            poolManager.settle{value: owed}();
        } else if (amount > 0) {
            uint256 received = int256(amount).toUint256();
            _idleEth += received;
            poolManager.take(Currency.wrap(address(0)), address(this), received);
        }
    }

    function _resolveUsdc(int128 amount) internal {
        Currency currency = Currency.wrap(address(usdc));
        if (amount < 0) {
            uint256 owed = (-int256(amount)).toUint256();
            uint256 available = _idleUsdc;
            if (owed > available) revert StrategyManager__InsufficientIdleUsdc(owed, available);
            _idleUsdc = available - owed;
            poolManager.sync(currency);
            usdc.safeTransfer(address(poolManager), owed);
            // forge-lint: disable-next-line(unused-return) — the settled amount equals `owed`, transferred above.
            poolManager.settle();
        } else if (amount > 0) {
            uint256 received = int256(amount).toUint256();
            _idleUsdc += received;
            poolManager.take(currency, address(this), received);
        }
    }

    /// @dev Zero-liquidity price-limit swap to `target` (exact input 1 wei): moves an empty pool's price at no cost.
    ///      With any liquidity in the way it moves value of at most 1 wei. Skipped if already there.
    function _repriceEmptyPool(uint160 target) internal returns (BalanceDelta) {
        (uint160 current,,,) = poolManager.getSlot0(poolId);
        if (current == target) return BalanceDelta.wrap(0);
        return poolManager.swap(
            _key(), SwapParams({zeroForOne: target < current, amountSpecified: -1, sqrtPriceLimitX96: target}), ""
        );
    }

    /// @dev Swaps (through the adapter) so that `eth`/`usdcAmt` match the ETH/USDC value split of [tickLower,
    ///      tickUpper] at the oracle price. Output measured by balance difference; min out = max(params floor,
    ///      oracle value × (1 − maxSlippageBps)). Updates idle balances. Returns the amounts after the swap.
    function _rebalance(
        OracleState memory o,
        int24 tickLower,
        int24 tickUpper,
        uint256 eth,
        uint256 usdcAmt,
        RecentreParams calldata params
    ) internal returns (uint256 swapIn, uint256 swapOut, uint256 ethAfter, uint256 usdcAfter) {
        (uint256 x1, uint256 y1) =
            LPMath.amountsRaw(o.sqrtPriceX96.toUint160(), tickLower, tickUpper, SPLIT_REF_LIQUIDITY);
        uint256 vx = Math.mulDiv(x1, o.price, ETH_VALUE_DIVISOR);
        uint256 ethValue = Math.mulDiv(eth, o.price, ETH_VALUE_DIVISOR);
        uint256 targetEthValue = Math.mulDiv(ethValue + usdcAmt, vx, vx + y1);
        uint256 slip = BPS - _rangeConfig.maxSlippageBps;
        (ethAfter, usdcAfter) = (eth, usdcAmt);
        if (ethValue > targetEthValue) {
            swapIn = Math.mulDiv(ethValue - targetEthValue, ETH_VALUE_DIVISOR, o.price);
            if (swapIn == 0) return (0, 0, ethAfter, usdcAfter);
            uint256 minOut = Math.max(params.minAmountOut, Math.mulDiv(swapIn, o.price * slip, ETH_VALUE_DIVISOR * BPS));
            swapOut = _swapEthForUsdc(swapIn, minOut, params.swapData);
            (ethAfter, usdcAfter) = (eth - swapIn, usdcAmt + swapOut);
        } else if (targetEthValue > ethValue) {
            swapIn = targetEthValue - ethValue;
            if (swapIn > usdcAmt) swapIn = usdcAmt;
            if (swapIn == 0) return (0, 0, ethAfter, usdcAfter);
            uint256 minOut = Math.max(params.minAmountOut, Math.mulDiv(swapIn, ETH_VALUE_DIVISOR * slip, o.price * BPS));
            swapOut = _swapUsdcForEth(swapIn, minOut, params.swapData);
            (ethAfter, usdcAfter) = (eth + swapOut, usdcAmt - swapIn);
        }
    }

    function _swapEthForUsdc(uint256 amountIn, uint256 minOut, bytes calldata data) internal returns (uint256 out) {
        ISwapAdapter adapter = _swapAdapter;
        if (address(adapter) == address(0)) revert StrategyManager__SwapAdapterNotSet();
        if (amountIn > _idleEth) revert StrategyManager__InsufficientIdleEth(amountIn, _idleEth);
        uint256 before = usdc.balanceOf(address(this));
        _idleEth -= amountIn;
        // forge-lint: disable-next-line(unused-return) — output measured by balance difference, not the return value.
        adapter.swap{value: amountIn}(address(0), address(usdc), amountIn, minOut, data);
        out = usdc.balanceOf(address(this)) - before;
        if (out < minOut) revert StrategyManager__SlippageExceeded(out, minOut);
        _idleUsdc += out;
    }

    function _swapUsdcForEth(uint256 amountIn, uint256 minOut, bytes calldata data) internal returns (uint256 out) {
        ISwapAdapter adapter = _swapAdapter;
        if (address(adapter) == address(0)) revert StrategyManager__SwapAdapterNotSet();
        if (amountIn > _idleUsdc) revert StrategyManager__InsufficientIdleUsdc(amountIn, _idleUsdc);
        uint256 before = address(this).balance;
        _idleUsdc -= amountIn;
        usdc.forceApprove(address(adapter), amountIn);
        // forge-lint: disable-next-line(unused-return) — output measured by balance difference, not the return value.
        adapter.swap(address(usdc), address(0), amountIn, minOut, data);
        usdc.forceApprove(address(adapter), 0);
        out = address(this).balance - before;
        if (out < minOut) revert StrategyManager__SlippageExceeded(out, minOut);
        _idleEth += out;
    }

    /// @dev Largest L that `eth`/`usdcAmt` (less 1 wei each, for the pool's round-up) fund on the range at `sqrtP`.
    function _liquidityFor(uint160 sqrtP, int24 tickLower, int24 tickUpper, uint256 eth, uint256 usdcAmt)
        internal
        pure
        returns (uint128)
    {
        return LiquidityAmounts.getLiquidityForAmounts(
            sqrtP,
            TickMath.getSqrtPriceAtTick(tickLower),
            TickMath.getSqrtPriceAtTick(tickUpper),
            eth > 0 ? eth - 1 : 0,
            usdcAmt > 0 ? usdcAmt - 1 : 0
        );
    }

    function _targetRangeAt(uint256 sqrtP) internal view returns (int24 tickLower, int24 tickUpper) {
        RangeConfig memory c = _rangeConfig;
        uint256 lowerF = Math.sqrt((BPS - c.widthBelowBps) * 1e32); // √(1 − w) × 1e18
        uint256 upperF = Math.sqrt((BPS + c.widthAboveBps) * 1e32, Math.Rounding.Ceil);
        uint160 sLower = Math.mulDiv(sqrtP, lowerF, WAD).toUint160();
        uint160 sUpper = Math.mulDiv(sqrtP, upperF, WAD, Math.Rounding.Ceil).toUint160();
        int24 tl = TickMath.getTickAtSqrtPrice(sLower);
        int24 tu = TickMath.getTickAtSqrtPrice(sUpper);
        if (TickMath.getSqrtPriceAtTick(tu) < sUpper) ++tu;
        tickLower = _floorTick(tl);
        tickUpper = -_floorTick(-tu);
    }

    function _floorTick(int24 t) internal pure returns (int24) {
        int24 r = t % TICK_SPACING;
        return r < 0 ? t - r - TICK_SPACING : t - r;
    }

    function _bufferTargetBps() internal view returns (uint256) {
        address v = _vault;
        return v == address(0) ? DEFAULT_BUFFER_TARGET_BPS : ICuratedVault(v).bufferTargetBps();
    }

    /// @dev HedgeIntentRaised after every re-centre / deployment (IStrategyManager NatSpec), from the RiskEngine.
    function _raiseHedgeIntent(uint160 sqrtP) internal {
        IRiskEngine risk = _hook.riskEngine();
        int256 deltaBook = risk.deltaBookAt(sqrtP);
        int256 hedge = risk.riskState().hedgePosition;
        emit HedgeIntentRaised(HedgeIntent({
                deltaBook: deltaBook,
                hedgePosition: hedge,
                gap: deltaBook + hedge,
                band: risk.hedgeBand(),
                timestamp: block.timestamp
            }));
    }

    /// @dev RiskEngine.setPosition (only the StrategyManager), read from the hook so a timelock swap is followed.
    function _pushPosition() internal {
        IRiskEngine risk = _hook.riskEngine();
        if (address(risk) != address(0)) risk.setPosition(_position, _idleEth);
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
        uint256 bound = _rangeConfig.maxPoolOracleDeviationBps;
        if (_deviationBps(sqrtPool, o.sqrtPriceX96) > bound) {
            revert StrategyManager__PoolOracleDeviation(LPMath.priceWadFromSqrtPriceX96(sqrtPool), o.price, bound);
        }
    }

    /// @dev |(sp/so)² − 1| in bps, rounded up, overflow-free (saturates at max for a ratio ≥ 1e18). s = |sp − so|/so
    ///      (WAD, up); (sp/so)² − 1 = s(2 + s) above, 1 − (sp/so)² = s(2 − s) below. An uninitialized pool
    ///      (sp = 0) gives 10,000 bps. Same formula as the hook's POOL_ORACLE_DEVIATION alert.
    function _deviationBps(uint160 sqrtPool, uint256 sqrtOracle) internal pure returns (uint256) {
        uint256 sp = sqrtPool;
        uint256 s =
            Math.mulDiv(sp > sqrtOracle ? sp - sqrtOracle : sqrtOracle - sp, WAD, sqrtOracle, Math.Rounding.Ceil);
        uint256 devWad;
        if (sp >= sqrtOracle) {
            if (s >= 1e36) return type(uint256).max;
            devWad = Math.mulDiv(s, 2 * WAD + s, WAD, Math.Rounding.Ceil);
        } else {
            devWad = Math.mulDiv(s, 2 * WAD - s, WAD, Math.Rounding.Ceil);
        }
        return Math.ceilDiv(devWad, 1e14);
    }

    /// @dev NAV at oracle `price` (USDC per ETH, 1e18) and `sqrtPriceX96` (the same price, pool orientation), all in
    ///      USDC (1e6), rounded down: position principal from `LPMath.amountsRaw` at the oracle sqrt price plus the
    ///      uncollected fees (`_uncollectedFees`), ETH valued at `price`. hedgeEquity, marginInTransit and accruedCosts
    ///      are 0 until E6.
    function _navAt(uint256 price, uint160 sqrtPriceX96) internal view returns (NavBreakdown memory b) {
        Position memory p = _position;
        if (p.liquidity != 0) {
            (uint256 amount0, uint256 amount1) = LPMath.amountsRaw(sqrtPriceX96, p.tickLower, p.tickUpper, p.liquidity);
            (uint256 fees0, uint256 fees1) = _uncollectedFees(p);
            b.positionValue = Math.mulDiv(amount0 + fees0, price, ETH_VALUE_DIVISOR) + amount1 + fees1;
        }
        b.idleUsdc = _idleUsdc;
        b.idleEthValue = Math.mulDiv(_idleEth, price, ETH_VALUE_DIVISOR);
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
                || c.widthAboveBps > MAX_WIDTH_BPS || c.edgeBufferBps >= Math.min(c.widthBelowBps, c.widthAboveBps)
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
