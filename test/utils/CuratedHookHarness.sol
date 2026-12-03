// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {HookConfig, RiskUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

/// @dev Test-only CuratedHook: exposes the transient pricing of the current swap (what afterSwap reads) and the pure
///      afterSwap helpers, for exact boundary tests. Same constructor and flags as CuratedHook.
contract CuratedHookHarness is CuratedHook {
    constructor(
        IPoolManager pm,
        address admin,
        Currency usdc_,
        IPriceOracle oracle_,
        IToxicityTrigger trigger_,
        IRiskEngine riskEngine_,
        HookConfig memory config_
    ) CuratedHook(pm, admin, usdc_, oracle_, trigger_, riskEngine_, config_) {}

    function swapPricing() external view returns (Pricing memory) {
        return _swapPricing();
    }

    function deviationBps(uint160 sqrtPool, uint256 sqrtOracle) external pure returns (uint256) {
        return _deviationBps(sqrtPool, sqrtOracle);
    }

    function validRiskUpdate(RiskUpdate memory u) external pure returns (bool) {
        return _validRiskUpdate(u);
    }
}
