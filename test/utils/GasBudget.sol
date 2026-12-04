// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {SafeCall} from "../../src/libraries/SafeCall.sol";

/// @title GasBudget — swap-path gas targets (ARCHITECTURE §12, BACKLOG C2/D3/D4/D5/I5)
/// @notice Routers rank pools by net output after gas, so the hook's call-outs must stay cheap.
///         Owner targets:
///           - added gas actually spent per swap on call-outs (oracle + trigger + RiskEngine) ≤ 60k
///           - integrator margin required by SafeCall's full-cap check                    ≤ 120k
///           - RiskEngine.recordSwap                                                       ≤ 40k
///         Caps are ~2× the measured in-cap cost. The margin target is the binding one: it limits the sum of caps to
///         ≈ 96k, so the in-cap costs may sum to ≈ 48k. The per-callee budgets below split that 48k.
library GasBudget {
    uint256 internal constant MAX_CALLOUT_SPEND = 60_000;
    uint256 internal constant MAX_INTEGRATOR_MARGIN = 120_000;
    uint256 internal constant MAX_RECORD_SWAP = 40_000;

    /// @notice Per-callee in-cap budgets (gas used inside the callee). Sum = 48k → caps 96k → margin ≈ 119.9k.
    ///         6k / 5.5k / 36.5k since 2026-12-03 (owner: 1.5k moved from RiskEngine to the CompositeTrigger).
    uint256 internal constant ORACLE_READ_BUDGET = 6_000;
    uint256 internal constant TRIGGER_BUDGET = 5_500;
    uint256 internal constant RECORD_SWAP_BUDGET = 36_500;

    /// @notice Final default caps (D5, owner rule: 2 × the max in-cap cost measured across all CallOutGasBase
    ///         instances): oracle 2 × 5,386 (A3), trigger 2 × 5,083 (B3 Composite, all rules on), RiskEngine
    ///         2 × max(C2, D3 instances). Mirrored by CuratedHook's defaults; the margin test is in CallOutGas.t.sol.
    uint256 internal constant ORACLE_CAP = 10_800;
    uint256 internal constant TRIGGER_CAP = 10_200;
    uint256 internal constant RISK_CAP = 56_100;

    uint256 internal constant CAP_FACTOR = 2;
    /// @notice Call frames from the router down to the hook in the v4 unlock pattern:
    ///         router → PoolManager.unlock → router.unlockCallback → PoolManager.swap → hook.
    uint256 internal constant ROUTER_DEPTH = 4;

    /// @notice Extra gas a swap must carry so SafeCall's full-cap checks pass even if every callee burns its cap
    ///         (README, "Integrators: gas limit for swaps in this pool").
    function integratorMargin(uint256 oracleGas, uint256 triggerGas, uint256 riskGas)
        internal
        pure
        returns (uint256 m)
    {
        m = SafeCall.requiredGas(oracleGas) + SafeCall.requiredGas(triggerGas) + SafeCall.requiredGas(riskGas);
        for (uint256 i; i < ROUTER_DEPTH; ++i) {
            m = (m * 64 + 62) / 63; // round up
        }
    }

    /// @notice Caps from measured in-cap costs (CAP_FACTOR ×).
    function capsFor(uint256 oracleCost, uint256 triggerCost, uint256 riskCost)
        internal
        pure
        returns (uint256, uint256, uint256)
    {
        return (oracleCost * CAP_FACTOR, triggerCost * CAP_FACTOR, riskCost * CAP_FACTOR);
    }
}
