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

import {
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    FEE_REASON_SURCHARGE_PAUSED,
    FEE_REASON_TRIGGER_FAILED,
    HookConfig,
    ORACLE_READ_RETURN_LENGTH,
    OracleState,
    TRIGGER_RETURN_LENGTH,
    WAD
} from "./interfaces/CuratedTypes.sol";
import {ICuratedHook} from "./interfaces/ICuratedHook.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {IRiskEngine} from "./interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";
import {Roles} from "./interfaces/Roles.sol";
import {FeeClamp} from "./libraries/FeeClamp.sol";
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
///      - D4: `_afterSwap` — `SafeCall.callExact` to `IRiskEngine.recordSwap`, events.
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
    struct Pricing {
        uint24 fee;
        uint256 multiplierWad;
        uint8 reason;
        bool oracleOk;
        uint256 oracleAge;
        uint256 oraclePrice;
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
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, p.fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    /// @dev D4: fail-open `SafeCall.callExact` to `IRiskEngine.recordSwap`, then SwapClassified / HedgeIntentRaised /
    ///      OutOfRange / Alert.
    function _afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        pure
        override
        returns (bytes4, int128)
    {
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
            oraclePrice: _tOraclePrice
        });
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
