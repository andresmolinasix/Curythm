// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {HedgeIntent, HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

/// @notice NOT a v4 hook: the ICuratedHook API with stored values, plus `emit*` helpers so keepers (Lane G) and
///         governance (Lane F) can be tested against the hook's ABI and events before Lane D exists.
contract MockCuratedHook is ICuratedHook {
    using PoolIdLibrary for PoolKey;

    address public strategyManager;
    IPriceOracle public oracle;
    IToxicityTrigger public trigger;
    IRiskEngine public riskEngine;
    HookConfig internal _config;
    bool public surchargePaused;
    PoolKey internal _poolKey;

    uint24 public quotedFee = 3000;
    uint256 public quotedMultiplier = 1e18;
    uint8 public quotedReason;

    // ------------------------------------------------------------------ test helpers
    function setPoolKey(PoolKey calldata key) external {
        _poolKey = key;
        emit PoolBound(key.toId());
    }

    function setQuote(uint24 fee, uint256 m, uint8 reason) external {
        (quotedFee, quotedMultiplier, quotedReason) = (fee, m, reason);
    }

    function emitSwapClassified(
        bool zeroForOne,
        int128 amount0,
        int128 amount1,
        uint24 feePips,
        uint256 m,
        bool flagged,
        uint256 age,
        uint8 reason
    ) external {
        emit SwapClassified(_poolKey.toId(), zeroForOne, amount0, amount1, feePips, m, flagged, age, reason);
    }

    function emitOutOfRange(int24 tick, int24 lower, int24 upper) external {
        emit OutOfRange(_poolKey.toId(), tick, lower, upper);
    }

    function emitAlert(uint8 code, uint256 value) external {
        emit Alert(_poolKey.toId(), code, value);
    }

    function emitHedgeIntent(HedgeIntent calldata intent) external {
        emit HedgeIntentRaised(intent);
    }

    // ------------------------------------------------------------------ ICuratedHook
    function config() external view returns (HookConfig memory) {
        return _config;
    }

    function poolKey() external view returns (PoolKey memory) {
        return _poolKey;
    }

    function poolId() external view returns (PoolId) {
        return _poolKey.toId();
    }

    function quoteFee(bool, int256) external view returns (uint24, uint256, uint8) {
        return (quotedFee, quotedMultiplier, quotedReason);
    }

    function registerStrategyManager(address s) external {
        if (strategyManager != address(0)) revert CuratedHook__StrategyAlreadyRegistered();
        strategyManager = s;
        emit StrategyManagerRegistered(s);
    }

    function setOracle(IPriceOracle o) external {
        oracle = o;
        emit OracleSet(address(o));
    }

    function setTrigger(IToxicityTrigger t) external {
        trigger = t;
        emit TriggerSet(address(t));
    }

    function setRiskEngine(IRiskEngine r) external {
        riskEngine = r;
        emit RiskEngineSet(address(r));
    }

    function setConfig(HookConfig calldata c) external {
        _config = c;
        emit ConfigSet(c);
    }

    function setMaxMultiplier(uint256 m) external {
        _config.maxMultiplierWad = m;
        emit MaxMultiplierSet(m);
    }

    function setSurchargePaused(bool p) external {
        surchargePaused = p;
        emit SurchargePausedSet(p);
    }
}
