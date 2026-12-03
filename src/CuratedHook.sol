// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {
    ALERT_ORACLE_AGE,
    ALERT_ORACLE_FAILED,
    ALERT_ORACLE_STALE,
    ALERT_POOL_ORACLE_DEVIATION,
    ALERT_RISK_FAILED,
    ALERT_TRIGGER_FAILED,
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    FEE_REASON_SURCHARGE_PAUSED,
    FEE_REASON_TRIGGER_FAILED,
    HedgeIntent,
    HookConfig,
    ORACLE_READ_RETURN_LENGTH,
    OracleState,
    RISK_FLAG_HEDGE_NEEDED,
    RISK_FLAG_LEFT_RANGE,
    RISK_RECORD_RETURN_LENGTH,
    RiskUpdate,
    SwapRecord,
    TRIGGER_RETURN_LENGTH,
    WAD
} from "./interfaces/CuratedTypes.sol";
import {ICuratedHook} from "./interfaces/ICuratedHook.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {IRiskEngine} from "./interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";
import {Roles} from "./interfaces/Roles.sol";
import {FeeClamp} from "./libraries/FeeClamp.sol";
import {HedgeBand} from "./libraries/HedgeBand.sol";
import {SafeCall} from "./libraries/SafeCall.sol";

/// @title CuratedHook — the Curated Liquidity Hook (v1) for the native-ETH/USDC dynamic-fee pool
/// @notice One pool per hook. v1 permissions exactly: beforeInitialize, afterInitialize, beforeAddLiquidity,
///         beforeRemoveLiquidity, beforeSwap, afterSwap (ARCHITECTURE §4). The hook never moves swappers' tokens.
///         Roles: DEFAULT_ADMIN_ROLE = the deployer during setup (S1), then the TimelockController; GUARDIAN_ROLE =
///         risk-reducing levers only (lower k, pause the surcharge; ARCHITECTURE §11).
/// @dev Build-up by task (lane D):
///      - D1 (this file's skeleton): permissions, constructor, views, `registerStrategyManager`, pool checks in
///        `beforeInitialize` (admin-only init, full PoolKey match, registered strategy, one pool) and binding in
///        `afterInitialize`; setters with access control and events (the guardian rules from ICuratedHook).
///      - D2: liquidity gate in `_beforeAddLiquidity` / `_beforeRemoveLiquidity` (only the StrategyManager).
///      - D3: `_price` — oracle and trigger through `SafeCall.staticcallExact`, fee via `FeeClamp` (fail-open);
///        the pricing of each swap goes to transient storage for afterSwap.
///      - D4: `_afterSwap` — `SafeCall.callExact` to `IRiskEngine.recordSwap`, SwapClassified, hedge/range events,
///        alerts.
///      - D5: parameter bounds (gas caps, integrator margin) in the setters.
///      Every external call the hook makes goes through `src/libraries/SafeCall.sol` (from D3). Call-out targets are
///      held in storage (timelock-settable) and their gas caps in `HookConfig`, so D3/D4 need no layout change.
contract CuratedHook is BaseHook, AccessControl, ICuratedHook {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    /// @notice Result of the fail-open pricing for one swap (D3), handed to afterSwap (D4).
    /// @param fee LP fee in pips actually charged (before OVERRIDE_FEE_FLAG).
    /// @param multiplierWad Effective multiplier: the trigger's m capped at maxMultiplierWad; 1e18 on any fallback.
    /// @param reason FEE_REASON_* code.
    /// @param oracleOk The oracle returned exactly 192 bytes with valid values (staleness not included).
    /// @param oracleAge block.timestamp − oracle timestamp (0 for a timestamp up to MAX_ORACLE_FUTURE_DRIFT ahead);
    ///        0 when !oracleOk.
    /// @param oraclePrice Oracle price (USDC/ETH, 1e18); 0 when !oracleOk.
    /// @param oracleSqrtPriceX96 Oracle sqrtPriceX96 (pool orientation, within v4's range); 0 when !oracleOk. Used by
    ///        afterSwap for the pool/oracle deviation alert.
    struct Pricing {
        uint24 fee;
        uint256 multiplierWad;
        uint8 reason;
        bool oracleOk;
        uint256 oracleAge;
        uint256 oraclePrice;
        uint160 oracleSqrtPriceX96;
    }

    /// @notice Required tick spacing of the bound pool (ARCHITECTURE §3).
    int24 public constant TICK_SPACING = 60;

    /// @notice An oracle timestamp more than this many seconds ahead of block.timestamp is invalid (ORACLE_FAILED).
    /// @dev = A1 `PriceOracle.MAX_MAX_FUTURE_DRIFT` (5 s): the oracle rejects updates further ahead than its
    ///      maxFutureDrift (default 1 s, timelock may raise it to at most 5 s), so a later timestamp can only come
    ///      from a faulty or compromised oracle. Without the bound such a timestamp would never go stale.
    uint256 public constant MAX_ORACLE_FUTURE_DRIFT = 5;

    /// @notice USDC, currency1 of the only pool this hook accepts (currency0 is native ETH).
    Currency public immutable usdc;

    address internal _strategyManager;
    IPriceOracle internal _oracle;
    IToxicityTrigger internal _trigger;
    IRiskEngine internal _riskEngine;
    HookConfig internal _config;
    bool internal _surchargePaused;
    PoolKey internal _poolKey;
    PoolId internal _poolId;

    // Pricing of the current swap, written by every beforeSwap and read by afterSwap of the same swap (D4). EIP-1153
    // transient storage: cleared at the end of the transaction. Only meaningful inside a swap.
    uint24 internal transient _tFee;
    uint256 internal transient _tMultiplierWad;
    uint8 internal transient _tReason;
    bool internal transient _tOracleOk;
    uint256 internal transient _tOracleAge;
    uint256 internal transient _tOraclePrice;
    uint160 internal transient _tOracleSqrtPriceX96;

    /// @param pm The v4 PoolManager.
    /// @param admin Initial DEFAULT_ADMIN_ROLE holder (the deployer; hands over to the timelock in S1).
    /// @param usdc_ USDC token (currency1 of the pool).
    /// @param oracle_ Price oracle (A1).
    /// @param trigger_ Toxicity trigger (B1/B2/B3).
    /// @param riskEngine_ RiskEngine (C2).
    /// @param config_ Initial parameters; must pass `FeeClamp.isValidConfig` and oracleAlertAge < maxOracleAge.
    constructor(
        IPoolManager pm,
        address admin,
        Currency usdc_,
        IPriceOracle oracle_,
        IToxicityTrigger trigger_,
        IRiskEngine riskEngine_,
        HookConfig memory config_
    ) BaseHook(pm) {
        if (
            admin == address(0) || Currency.unwrap(usdc_) == address(0) || address(oracle_) == address(0)
                || address(trigger_) == address(0) || address(riskEngine_) == address(0)
        ) revert CuratedHook__ParameterOutOfBounds();
        _checkConfig(config_);

        usdc = usdc_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _oracle = oracle_;
        _trigger = trigger_;
        _riskEngine = riskEngine_;
        _config = config_;
        emit OracleSet(address(oracle_));
        emit TriggerSet(address(trigger_));
        emit RiskEngineSet(address(riskEngine_));
        emit ConfigSet(config_);
    }

    // ================================================================== permissions

    /// @inheritdoc BaseHook
    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeInitialize = true;
        p.afterInitialize = true;
        p.beforeAddLiquidity = true;
        p.beforeRemoveLiquidity = true;
        p.beforeSwap = true;
        p.afterSwap = true;
    }

    // ================================================================== views

    /// @inheritdoc ICuratedHook
    function strategyManager() external view returns (address) {
        return _strategyManager;
    }

    /// @inheritdoc ICuratedHook
    function oracle() external view returns (IPriceOracle) {
        return _oracle;
    }

    /// @inheritdoc ICuratedHook
    function trigger() external view returns (IToxicityTrigger) {
        return _trigger;
    }

    /// @inheritdoc ICuratedHook
    function riskEngine() external view returns (IRiskEngine) {
        return _riskEngine;
    }

    /// @inheritdoc ICuratedHook
    function config() external view returns (HookConfig memory) {
        return _config;
    }

    /// @inheritdoc ICuratedHook
    function surchargePaused() external view returns (bool) {
        return _surchargePaused;
    }

    /// @inheritdoc ICuratedHook
    function poolKey() external view returns (PoolKey memory) {
        return _poolKey;
    }

    /// @inheritdoc ICuratedHook
    function poolId() external view returns (PoolId) {
        return _poolId;
    }

    /// @inheritdoc ICuratedHook
    /// @dev Exactly the beforeSwap pricing (`_price`), against the current pool price. Never reverts because of the
    ///      oracle or the trigger; like a swap it reverts `SafeCall__InsufficientGas` if the caller supplies too
    ///      little gas to forward the full caps.
    function quoteFee(bool zeroForOne, int256 amountSpecified)
        external
        view
        returns (uint24 feePips, uint256 multiplierWad, uint8 reason)
    {
        Pricing memory p = _price(zeroForOne, amountSpecified);
        return (p.fee, p.multiplierWad, p.reason);
    }

    // ================================================================== setup

    /// @inheritdoc ICuratedHook
    /// @dev DEFAULT_ADMIN_ROLE, once, non-zero. Initialization requires a registered strategy, so after the pool is
    ///      bound this always reverts `CuratedHook__StrategyAlreadyRegistered`: the once-only check also enforces
    ///      "before pool initialization".
    function registerStrategyManager(address strategyManager_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_strategyManager != address(0)) revert CuratedHook__StrategyAlreadyRegistered();
        if (strategyManager_ == address(0)) revert CuratedHook__ParameterOutOfBounds();
        _strategyManager = strategyManager_;
        emit StrategyManagerRegistered(strategyManager_);
    }

    // ================================================================== parameters (timelock)

    /// @inheritdoc ICuratedHook
    function setOracle(IPriceOracle newOracle) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(newOracle) == address(0)) revert CuratedHook__ParameterOutOfBounds();
        _oracle = newOracle;
        emit OracleSet(address(newOracle));
    }

    /// @inheritdoc ICuratedHook
    function setTrigger(IToxicityTrigger newTrigger) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(newTrigger) == address(0)) revert CuratedHook__ParameterOutOfBounds();
        _trigger = newTrigger;
        emit TriggerSet(address(newTrigger));
    }

    /// @inheritdoc ICuratedHook
    function setRiskEngine(IRiskEngine newRiskEngine) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(newRiskEngine) == address(0)) revert CuratedHook__ParameterOutOfBounds();
        _riskEngine = newRiskEngine;
        emit RiskEngineSet(address(newRiskEngine));
    }

    /// @inheritdoc ICuratedHook
    /// @dev D1 checks the fee/multiplier config and oracleAlertAge < maxOracleAge; D5 adds the gas-cap bounds.
    function setConfig(HookConfig calldata newConfig) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _checkConfig(newConfig);
        _config = newConfig;
        emit ConfigSet(newConfig);
    }

    // ================================================================== risk levers

    /// @inheritdoc ICuratedHook
    /// @dev Admin (timelock): any value in [1e18, 2e18] (FeeClamp bounds). Guardian: only ≤ the current cap, still
    ///      ≥ 1e18, else `CuratedHook__NotRiskReducing`. Anyone else: AccessControlUnauthorizedAccount(GUARDIAN_ROLE).
    function setMaxMultiplier(uint256 newMaxMultiplierWad) external {
        if (newMaxMultiplierWad < WAD || newMaxMultiplierWad > FeeClamp.MAX_MULTIPLIER_WAD) {
            revert CuratedHook__ParameterOutOfBounds();
        }
        if (!hasRole(DEFAULT_ADMIN_ROLE, msg.sender)) {
            _checkRole(Roles.GUARDIAN_ROLE);
            if (newMaxMultiplierWad > _config.maxMultiplierWad) revert CuratedHook__NotRiskReducing();
        }
        _config.maxMultiplierWad = newMaxMultiplierWad;
        emit MaxMultiplierSet(newMaxMultiplierWad);
    }

    /// @inheritdoc ICuratedHook
    /// @dev Admin (timelock): pause or unpause. Guardian: pause only (unpause → `CuratedHook__NotRiskReducing`).
    function setSurchargePaused(bool paused) external {
        if (!hasRole(DEFAULT_ADMIN_ROLE, msg.sender)) {
            _checkRole(Roles.GUARDIAN_ROLE);
            if (!paused) revert CuratedHook__NotRiskReducing();
        }
        _surchargePaused = paused;
        emit SurchargePausedSet(paused);
    }

    // ================================================================== callbacks

    /// @dev Admin-only initialization of exactly the pool this hook was built for (owner decision 2026-12-03):
    ///      sender holds DEFAULT_ADMIN_ROLE; currency0 = native ETH, currency1 = `usdc`, hooks = this
    ///      (`CuratedHook__ParameterOutOfBounds`); fee = DYNAMIC_FEE_FLAG; tickSpacing = 60; a StrategyManager is
    ///      registered; no pool bound yet. Through the PoolManager `key.hooks` is always this hook (it only calls the
    ///      hook named in the key); the check makes the callback's contract explicit and is tested by calling it as
    ///      the PoolManager.
    function _beforeInitialize(address sender, PoolKey calldata key, uint160) internal view override returns (bytes4) {
        if (!hasRole(DEFAULT_ADMIN_ROLE, sender)) revert AccessControlUnauthorizedAccount(sender, DEFAULT_ADMIN_ROLE);
        if (
            Currency.unwrap(key.currency0) != address(0) || Currency.unwrap(key.currency1) != Currency.unwrap(usdc)
                || address(key.hooks) != address(this)
        ) revert CuratedHook__ParameterOutOfBounds();
        if (key.fee != LPFeeLibrary.DYNAMIC_FEE_FLAG) revert CuratedHook__NotDynamicFee(key.fee);
        if (key.tickSpacing != TICK_SPACING) revert CuratedHook__InvalidTickSpacing(key.tickSpacing);
        if (_strategyManager == address(0)) revert CuratedHook__StrategyNotRegistered();
        if (PoolId.unwrap(_poolId) != bytes32(0)) revert CuratedHook__PoolAlreadyBound();
        return this.beforeInitialize.selector;
    }

    /// @dev Binds the PoolKey (one pool per hook). RiskEngine accumulators start at zero (C2).
    function _afterInitialize(address, PoolKey calldata key, uint160, int24) internal override returns (bytes4) {
        _poolKey = key;
        PoolId id = key.toId();
        _poolId = id;
        emit PoolBound(id);
        return this.afterInitialize.selector;
    }

    /// @dev Liquidity gate (D2): only the registered StrategyManager may add liquidity, which rules out third-party
    ///      and JIT liquidity (ARCHITECTURE §3, §11). `sender` is msg.sender of `PoolManager.modifyLiquidity`, so the
    ///      strategy must call the PoolManager itself inside its own unlock callback; routers are rejected too.
    ///      Donations are not gated (v1 has no beforeDonate permission): a donation only pays the in-range liquidity,
    ///      which is the strategy's, so it can only add value (E5 keeps it from skewing NAV per share).
    function _beforeAddLiquidity(address sender, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        _checkStrategy(sender);
        return this.beforeAddLiquidity.selector;
    }

    /// @dev Same gate as `_beforeAddLiquidity`.
    function _beforeRemoveLiquidity(address sender, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        _checkStrategy(sender);
        return this.beforeRemoveLiquidity.selector;
    }

    /// @dev Fail-open pricing (ARCHITECTURE §5): returns `_price(...).fee | OVERRIDE_FEE_FLAG` and records the pricing
    ///      in transient storage for afterSwap. Never reverts because of the oracle or the trigger; reverts
    ///      `SafeCall__InsufficientGas` only when the swap itself carries too little gas (T22).
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata params, bytes calldata)
        internal
        virtual
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        Pricing memory p = _price(params.zeroForOne, params.amountSpecified);
        _tFee = p.fee;
        _tMultiplierWad = p.multiplierWad;
        _tReason = p.reason;
        _tOracleOk = p.oracleOk;
        _tOracleAge = p.oracleAge;
        _tOraclePrice = p.oraclePrice;
        _tOracleSqrtPriceX96 = p.oracleSqrtPriceX96;
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, p.fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    /// @dev Accounting (ARCHITECTURE §4, D4), never reverting because of a dependency:
    ///      1. reads this swap's pricing from transient storage (`_swapPricing`, written by beforeSwap) and the pool's
    ///         post-swap sqrtPrice and tick (StateLibrary, trusted PoolManager as in `_price`);
    ///      2. `IRiskEngine.recordSwap(SwapRecord)` through `SafeCall.callExact` (riskGas cap, exactly 192 bytes). A
    ///         failed call or an out-of-bounds `RiskUpdate` (`_validRiskUpdate`) → Alert(RISK_FAILED), no hedge or
    ///         range events. Otherwise HedgeIntentRaised iff RISK_FLAG_HEDGE_NEEDED (intent = HedgeBand.fromUpdate)
    ///         and OutOfRange iff RISK_FLAG_LEFT_RANGE;
    ///      3. SwapClassified;
    ///      4. alerts (`_alerts`), also while the surcharge is paused.
    ///      When the oracle read failed, `oracleAge` is type(uint256).max in both the SwapRecord and SwapClassified
    ///      (CuratedTypes `SwapRecord.oracleAge`) and `oraclePrice` is 0. The only revert left is
    ///      `SafeCall__InsufficientGas` when the swap carries too little gas to forward the riskGas cap (T22).
    function _afterSwap(address, PoolKey calldata, SwapParams calldata params, BalanceDelta delta, bytes calldata)
        internal
        virtual
        override
        returns (bytes4, int128)
    {
        Pricing memory p = _swapPricing();
        (uint160 sqrtPriceAfter, int24 tickAfter,,) = poolManager.getSlot0(_poolId);
        SwapRecord memory r = SwapRecord({
            zeroForOne: params.zeroForOne,
            amount0: delta.amount0(),
            amount1: delta.amount1(),
            feePips: p.fee,
            multiplierWad: p.multiplierWad,
            flagged: p.multiplierWad > WAD,
            oraclePrice: p.oraclePrice,
            oracleAge: p.oracleOk ? p.oracleAge : type(uint256).max,
            sqrtPriceX96After: sqrtPriceAfter,
            tickAfter: tickAfter,
            feeReason: p.reason
        });
        _recordRisk(r);
        emit SwapClassified(
            _poolId, r.zeroForOne, r.amount0, r.amount1, r.feePips, r.multiplierWad, r.flagged, r.oracleAge, r.feeReason
        );
        _alerts(p, sqrtPriceAfter);
        return (this.afterSwap.selector, 0);
    }

    // ================================================================== internals

    /// @dev The fail-open pricing shared by beforeSwap and quoteFee (ARCHITECTURE §5, ICuratedHook NatSpec):
    ///      1. oracle `read()` through `SafeCall.staticcallExact` (oracleGas cap, exactly 192 bytes), then value checks
    ///         (`_validOracle`); failure → base fee, ORACLE_FAILED;
    ///      2. surcharge paused → base fee, SURCHARGE_PAUSED (takes precedence; the oracle outcome is still recorded
    ///         so afterSwap can report age and alerts);
    ///      3. age > maxOracleAge → base fee, ORACLE_STALE;
    ///      4. trigger `multiplier()` through `SafeCall.staticcallExact` (triggerGas cap, exactly 32 bytes) with the
    ///         pre-swap pool price; failure → base fee, TRIGGER_FAILED;
    ///      5. fee = FeeClamp.fee(baseFee, m, maxMultiplierWad, minFee, maxFee); SURCHARGED iff capped m > 1x.
    ///      The pool price is read from the PoolManager with StateLibrary (extsload) directly, not through SafeCall:
    ///      the PoolManager is the trusted caller of this callback, not a swappable dependency (SafeCall's scope is the
    ///      oracle, the trigger and afterSwap's call-outs, §5).
    function _price(bool zeroForOne, int256 amountSpecified) internal view returns (Pricing memory p) {
        uint24 baseFee = _config.baseFee;
        p.fee = baseFee;
        p.multiplierWad = WAD;

        (bool ok, bytes memory data) = SafeCall.staticcallExact(
            address(_oracle), _config.oracleGas, abi.encodeCall(IPriceOracle.read, ()), ORACLE_READ_RETURN_LENGTH
        );
        OracleState memory o;
        if (ok) {
            o = abi.decode(data, (OracleState));
            ok = _validOracle(o);
        }
        if (ok) {
            p.oracleOk = true;
            p.oraclePrice = o.price;
            p.oracleAge = block.timestamp > o.timestamp ? block.timestamp - o.timestamp : 0;
            // forge-lint: disable-next-line(unsafe-typecast) — `_validOracle` bounds it below MAX_SQRT_PRICE (uint160).
            p.oracleSqrtPriceX96 = uint160(o.sqrtPriceX96);
        }

        if (_surchargePaused) {
            p.reason = FEE_REASON_SURCHARGE_PAUSED;
            return p;
        }
        if (!ok) {
            p.reason = FEE_REASON_ORACLE_FAILED;
            return p;
        }
        if (p.oracleAge > _config.maxOracleAge) {
            p.reason = FEE_REASON_ORACLE_STALE;
            return p;
        }

        (uint160 sqrtPriceX96,,,) = poolManager.getSlot0(_poolId);
        (ok, data) = SafeCall.staticcallExact(
            address(_trigger),
            _config.triggerGas,
            abi.encodeCall(IToxicityTrigger.multiplier, (zeroForOne, amountSpecified, sqrtPriceX96, o)),
            TRIGGER_RETURN_LENGTH
        );
        if (!ok) {
            p.reason = FEE_REASON_TRIGGER_FAILED;
            return p;
        }

        uint256 m = abi.decode(data, (uint256));
        uint256 cap = _config.maxMultiplierWad;
        if (m > cap) m = cap;
        p.multiplierWad = m;
        p.fee = FeeClamp.fee(baseFee, m, cap, _config.minFee, _config.maxFee);
        p.reason = m > WAD ? FEE_REASON_SURCHARGED : FEE_REASON_BASE;
    }

    /// @dev The pricing recorded by the current swap's beforeSwap (transient). Only meaningful inside a swap, i.e. in
    ///      afterSwap (D4); outside a swap it holds the last swap of this transaction, or zeros.
    function _swapPricing() internal view returns (Pricing memory p) {
        p = Pricing({
            fee: _tFee,
            multiplierWad: _tMultiplierWad,
            reason: _tReason,
            oracleOk: _tOracleOk,
            oracleAge: _tOracleAge,
            oraclePrice: _tOraclePrice,
            oracleSqrtPriceX96: _tOracleSqrtPriceX96
        });
    }

    /// @dev Step 2 of afterSwap: the fail-open RiskEngine call and the events derived from its `RiskUpdate`.
    function _recordRisk(SwapRecord memory r) internal {
        (bool ok, bytes memory data) = SafeCall.callExact(
            address(_riskEngine),
            _config.riskGas,
            abi.encodeCall(IRiskEngine.recordSwap, (r)),
            RISK_RECORD_RETURN_LENGTH
        );
        RiskUpdate memory u;
        if (ok) {
            u = abi.decode(data, (RiskUpdate));
            ok = _validRiskUpdate(u);
        }
        if (!ok) {
            emit Alert(_poolId, ALERT_RISK_FAILED, 0);
            return;
        }
        if (u.flags & RISK_FLAG_HEDGE_NEEDED != 0) {
            (, HedgeIntent memory intent) = HedgeBand.fromUpdate(u);
            emit HedgeIntentRaised(intent);
        }
        if (u.flags & RISK_FLAG_LEFT_RANGE != 0) {
            // forge-lint: disable-next-line(unsafe-typecast) — `_validRiskUpdate` bounds both to [MIN_TICK, MAX_TICK].
            emit OutOfRange(_poolId, r.tickAfter, int24(u.tickLower), int24(u.tickUpper));
        }
    }

    /// @dev Bounds that keep afterSwap revert-free on any 192-byte payload (fail-open, §5):
    ///      |deltaBook| and |hedgePosition| ≤ type(int256).max / 2, so `HedgeBand.build`'s checked
    ///      `deltaBook + hedgePosition` cannot overflow; tickLower and tickUpper within [MIN_TICK, MAX_TICK], so the
    ///      int24 casts for OutOfRange are exact; and tickLower < tickUpper when RISK_FLAG_LEFT_RANGE is set (a range is
    ///      only reported when there is one: with no position the RiskEngine returns an empty range and no flag).
    function _validRiskUpdate(RiskUpdate memory u) internal pure returns (bool) {
        int256 half = type(int256).max / 2;
        int256 minTick = TickMath.MIN_TICK;
        int256 maxTick = TickMath.MAX_TICK;
        bool ok = u.deltaBook >= -half && u.deltaBook <= half && u.hedgePosition >= -half && u.hedgePosition <= half
            && u.tickLower >= minTick && u.tickLower <= maxTick && u.tickUpper >= minTick && u.tickUpper <= maxTick;
        if (ok && u.flags & RISK_FLAG_LEFT_RANGE != 0) ok = u.tickLower < u.tickUpper;
        return ok;
    }

    /// @dev Step 4 of afterSwap. At most one oracle alert: ORACLE_FAILED (value 0) if the read failed, else
    ///      ORACLE_STALE (value age) if age > maxOracleAge, else ORACLE_AGE (value age) if age > oracleAlertAge.
    ///      POOL_ORACLE_DEVIATION (value bps, rounded up) when the oracle read is valid and the post-swap pool price
    ///      deviates from the oracle price by more than maxPoolOracleDeviationBps. TRIGGER_FAILED (value 0) when the
    ///      fee fell back because of the trigger.
    function _alerts(Pricing memory p, uint160 sqrtPriceAfter) internal {
        PoolId id = _poolId;
        if (!p.oracleOk) {
            emit Alert(id, ALERT_ORACLE_FAILED, 0);
        } else {
            if (p.oracleAge > _config.maxOracleAge) emit Alert(id, ALERT_ORACLE_STALE, p.oracleAge);
            else if (p.oracleAge > _config.oracleAlertAge) emit Alert(id, ALERT_ORACLE_AGE, p.oracleAge);
            uint256 dev = _deviationBps(sqrtPriceAfter, p.oracleSqrtPriceX96);
            if (dev > _config.maxPoolOracleDeviationBps) emit Alert(id, ALERT_POOL_ORACLE_DEVIATION, dev);
        }
        if (p.reason == FEE_REASON_TRIGGER_FAILED) emit Alert(id, ALERT_TRIGGER_FAILED, 0);
    }

    /// @dev |P_pool / P_oracle − 1| in bps, rounded up, from the two sqrtPrices (both pool orientation, so the price
    ///      ratio is the square of the sqrt ratio). With s = |√P_pool − √P_oracle| / √P_oracle (WAD, rounded up):
    ///      pool above oracle → (1 + s)² − 1 = s(2 + s); pool below → 1 − (1 − s)² = s(2 − s). Both are increasing in
    ///      s, so rounding s up only rounds the result up. Overflow-free for any uint160 / non-zero uint256 inputs:
    ///      s ≥ 1e36 (sqrt ratio above 1e18, far outside any v4 price pair that matters) saturates to type(uint256).max;
    ///      below it, s(2 + s) < 1e73. `sqrtOracle` is non-zero (`_validOracle`).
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

    /// @dev Semantic checks after decoding (fail-open, §5): non-zero price and timestamp, sqrtPriceX96 within v4's
    ///      [MIN_SQRT_PRICE, MAX_SQRT_PRICE), timestamp at most MAX_ORACLE_FUTURE_DRIFT ahead, direction ∈ {-1, 0, 1}.
    function _validOracle(OracleState memory o) internal view returns (bool) {
        int256 d = o.lastMove.direction;
        return o.price != 0 && o.timestamp != 0 && o.timestamp <= block.timestamp + MAX_ORACLE_FUTURE_DRIFT
            && o.sqrtPriceX96 >= TickMath.MIN_SQRT_PRICE && o.sqrtPriceX96 < TickMath.MAX_SQRT_PRICE && d >= -1
            && d <= 1;
    }

    /// @dev Reverts `CuratedHook__NotStrategyManager(sender)` unless `sender` is the registered StrategyManager.
    function _checkStrategy(address sender) internal view {
        if (sender != _strategyManager) revert CuratedHook__NotStrategyManager(sender);
    }

    /// @dev Config checks shared by the constructor and `setConfig` (D5 adds the gas-cap bounds).
    function _checkConfig(HookConfig memory c) internal pure {
        if (
            !FeeClamp.isValidConfig(c.baseFee, c.minFee, c.maxFee, c.maxMultiplierWad)
                || c.oracleAlertAge >= c.maxOracleAge
        ) revert CuratedHook__ParameterOutOfBounds();
    }
}
