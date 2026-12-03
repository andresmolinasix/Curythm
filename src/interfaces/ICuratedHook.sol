// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {HookConfig} from "./CuratedTypes.sol";
import {ICuratedEvents} from "./ICuratedEvents.sol";
import {IPriceOracle} from "./IPriceOracle.sol";
import {IRiskEngine} from "./IRiskEngine.sol";
import {IToxicityTrigger} from "./IToxicityTrigger.sol";

/// @title ICuratedHook — the hook's own API (the v4 callbacks come from IHooks via OpenZeppelin BaseHook)
/// @notice v1 permissions (exactly): beforeInitialize, afterInitialize, beforeAddLiquidity, beforeRemoveLiquidity,
///         beforeSwap, afterSwap. No return-delta callbacks, no JIT, no custom curve; the hook never moves swappers'
///         tokens (ARCHITECTURE §4). One pool per hook in v1.
///
///         Callback rules (implemented by CuratedHook, listed here so the interface is the spec):
///         - beforeInitialize: revert unless fee == DYNAMIC_FEE_FLAG, tickSpacing == 60, a StrategyManager is
///           registered, and no pool is bound yet.
///         - afterInitialize: bind the PoolKey; RiskEngine accumulators start at zero.
///         - beforeAdd/RemoveLiquidity: revert `CuratedHook__NotStrategyManager` unless `sender == strategyManager()`.
///         - beforeSwap: fail-open pricing (§5): gas-capped staticcall to oracle.read() with exact length check →
///           staleness check against block.timestamp → gas-capped staticcall to trigger.multiplier() with exact
///           length check → fee = clamp(baseFee × min(m, maxMultiplierWad), minFee, maxFee) | OVERRIDE_FEE_FLAG.
///           Any failure → baseFee. Never reverts because of oracle/trigger.
///         - afterSwap: fail-open, gas-capped call to riskEngine.recordSwap(); emits SwapClassified, and from its
///           result HedgeIntentRaised / OutOfRange; emits Alert on oracle age/failure. Never reverts because of the
///           RiskEngine.
///         - Every call-out uses `SafeCall` (src/libraries/SafeCall.sol): exact-length return check, bounded copy
///           (no returnbomb), and a revert `SafeCall__InsufficientGas` when the swap was sent with too little gas to
///           forward the full cap. That revert is caused by the swapper's own gas limit, not by a dependency, and it
///           stops gas starvation being used to fail open and escape the surcharge.
interface ICuratedHook is ICuratedEvents {
    // ------------------------------------------------------------------ events

    /// @notice One per swap (afterSwap). `flagged` = a multiplier > 1x was applied.
    event SwapClassified(
        PoolId indexed poolId,
        bool zeroForOne,
        int128 amount0,
        int128 amount1,
        uint24 feePips,
        uint256 multiplierWad,
        bool flagged,
        uint256 oracleAge,
        uint8 reason
    );

    /// @notice The pool tick left the strategy's active range during this swap (wake-up for the range keeper).
    event OutOfRange(PoolId indexed poolId, int24 tick, int24 tickLower, int24 tickUpper);

    /// @notice Operational alert (ALERT_* codes in CuratedTypes). `value` is code-specific (e.g. oracle age).
    event Alert(PoolId indexed poolId, uint8 indexed code, uint256 value);

    event StrategyManagerRegistered(address indexed strategyManager);
    event PoolBound(PoolId indexed poolId);
    event OracleSet(address indexed oracle);
    event TriggerSet(address indexed trigger);
    event RiskEngineSet(address indexed riskEngine);
    event ConfigSet(HookConfig config);
    event MaxMultiplierSet(uint256 maxMultiplierWad);
    event SurchargePausedSet(bool paused);

    // ------------------------------------------------------------------ errors
    error CuratedHook__NotStrategyManager(address sender);
    error CuratedHook__NotDynamicFee(uint24 fee);
    error CuratedHook__InvalidTickSpacing(int24 tickSpacing);
    error CuratedHook__StrategyNotRegistered();
    error CuratedHook__StrategyAlreadyRegistered();
    error CuratedHook__PoolAlreadyBound();
    error CuratedHook__ParameterOutOfBounds();
    error CuratedHook__NotRiskReducing();

    // ------------------------------------------------------------------ views
    function strategyManager() external view returns (address);
    function oracle() external view returns (IPriceOracle);
    function trigger() external view returns (IToxicityTrigger);
    function riskEngine() external view returns (IRiskEngine);
    function config() external view returns (HookConfig memory);
    function surchargePaused() external view returns (bool);
    function poolKey() external view returns (PoolKey memory);
    function poolId() external view returns (PoolId);

    /// @notice Fee a swap would pay right now (for quoters/routers and the depth-bootstrapping gate, §13).
    ///         Same fail-open logic as beforeSwap; never reverts.
    function quoteFee(bool zeroForOne, int256 amountSpecified)
        external
        view
        returns (uint24 feePips, uint256 multiplierWad, uint8 reason);

    // ------------------------------------------------------------------ setup (admin, once)

    /// @notice Register the only address allowed to add/remove liquidity. Once, before pool initialization.
    function registerStrategyManager(address strategyManager_) external;

    // ------------------------------------------------------------------ parameters (timelock; bounds in code)
    function setOracle(IPriceOracle newOracle) external;
    function setTrigger(IToxicityTrigger newTrigger) external;
    function setRiskEngine(IRiskEngine newRiskEngine) external;
    function setConfig(HookConfig calldata newConfig) external;

    // ------------------------------------------------------------------ risk levers
    /// @notice Timelock: any value within bounds (≤ 2e18). Guardian (the Guardian contract, the only GUARDIAN_ROLE
    ///         holder): any value within bounds; it lowers k on a tighten and restores the saved cap on a relax its
    ///         provenance rules allow (design/changes/F1.md).
    function setMaxMultiplier(uint256 newMaxMultiplierWad) external;
    /// @notice Guardian may pause (true). Unpause (false): the timelock, or the Guardian contract when its provenance
    ///         rules allow (design/changes/F1.md).
    function setSurchargePaused(bool paused) external;
}
