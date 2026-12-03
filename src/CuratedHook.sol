// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

import {FEE_REASON_BASE, HookConfig, WAD} from "./interfaces/CuratedTypes.sol";
import {ICuratedHook} from "./interfaces/ICuratedHook.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {IRiskEngine} from "./interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";
import {Roles} from "./interfaces/Roles.sol";
import {FeeClamp} from "./libraries/FeeClamp.sol";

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
///      - D3: `_price` — oracle and trigger through `SafeCall.staticcallExact`, fee via `FeeClamp` (fail-open).
///      - D4: `_afterSwap` — `SafeCall.callExact` to `IRiskEngine.recordSwap`, events.
///      - D5: parameter bounds (gas caps, integrator margin) in the setters.
///      Every external call the hook makes goes through `src/libraries/SafeCall.sol` (from D3). Call-out targets are
///      held in storage (timelock-settable) and their gas caps in `HookConfig`, so D3/D4 need no layout change.
contract CuratedHook is BaseHook, AccessControl, ICuratedHook {
    using PoolIdLibrary for PoolKey;

    /// @notice Required tick spacing of the bound pool (ARCHITECTURE §3).
    int24 public constant TICK_SPACING = 60;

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
    /// @dev D1 stub: the base fee (D3 replaces `_price` with the fail-open oracle/trigger pricing).
    function quoteFee(bool zeroForOne, int256 amountSpecified)
        external
        view
        returns (uint24 feePips, uint256 multiplierWad, uint8 reason)
    {
        return _price(zeroForOne, amountSpecified);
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

    /// @dev Returns `_price(...)` with OVERRIDE_FEE_FLAG. D3 fills `_price`; D4 may carry its result to afterSwap.
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata params, bytes calldata)
        internal
        view
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        (uint24 fee,,) = _price(params.zeroForOne, params.amountSpecified);
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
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

    /// @dev Fee for a swap. D1 stub: the base fee at 1x. D3: oracle → staleness → trigger → FeeClamp, fail-open.
    function _price(bool, int256) internal view returns (uint24 feePips, uint256 multiplierWad, uint8 reason) {
        return (_config.baseFee, WAD, FEE_REASON_BASE);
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
