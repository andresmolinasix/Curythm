// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {HookConfig, SwapRecord} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {MockLiquidityStrategy} from "../mocks/MockLiquidityStrategy.sol";
import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {MockToxicityTrigger} from "../mocks/MockToxicityTrigger.sol";
import {Fixtures} from "./Fixtures.sol";
import {GasBudget} from "./GasBudget.sol";

/// @title CuratedHookFixtures — Fixtures with the real CuratedHook behind the pool (lane D)
/// @notice Deploys the T0.3 stack, mock trigger / RiskEngine, a MockLiquidityStrategy (the registered StrategyManager)
///         and CuratedHook at a mined v1-flag address (admin = this test), registers the strategy, initializes the
///         ETH/USDC pool and seeds liquidity through the strategy's own unlock callback (the only path the D2 liquidity
///         gate allows; the Fixtures router helper `addLiquidity` is rejected for this pool).
/// @dev `strategyViews` (MockStrategyManager) stays available for IStrategyManager views; it is not registered.
abstract contract CuratedHookFixtures is Fixtures {
    CuratedHook internal curatedHook;
    MockToxicityTrigger internal mockTrigger;
    MockRiskEngine internal mockRisk;
    /// @notice The registered StrategyManager: adds/removes liquidity through its own unlock callback.
    MockLiquidityStrategy internal strategy;
    /// @notice IStrategyManager view mock (not registered on the hook).
    MockStrategyManager internal strategyViews;

    /// @notice Default HookConfig for tests against the MOCKS: base 3000 pips, fees clamped to [2400, 6000]
    ///         (0.8x–2x), k = 2.0, oracle alert 330 s < hard max 360 s, pool-vs-oracle alert at 10 bps.
    ///         Gas caps 20k / 11k / 65k (margin 119,841 ≤ 120k, D5): above the real contracts' caps because the mocks
    ///         keep unpacked state. Measured in-cap (2026-12-03, isolated tx): MockPriceOracle.read ≈ 18.6k (7 cold
    ///         slots); MockToxicityTrigger.multiplier ≈ 9.6k; MockRiskEngine.recordSwap ≈ 64.6k when every stored
    ///         record slot changes (7 record slots + 3 counters, non-zero → non-zero, plus the RiskUpdate reads), and
    ///         more on zero → non-zero, which is why `deployCuratedHookStack` pre-warms it. The 60k risk cap first
    ///         proposed is below that, so the trigger cap gives up 4k. Tests with the real contracts set
    ///         `budgetHookConfig()`.
    function defaultHookConfig() internal pure virtual returns (HookConfig memory) {
        return HookConfig({
            baseFee: 3000,
            minFee: 2400,
            maxFee: 6000,
            maxMultiplierWad: 2e18,
            oracleAlertAge: 330,
            maxOracleAge: 360,
            oracleGas: 20_000,
            triggerGas: 11_000,
            riskGas: 65_000,
            maxPoolOracleDeviationBps: 10
        });
    }

    /// @notice The default config with the final default gas caps (D5: 2 × the max measured in-cap cost,
    ///         GasBudget.ORACLE_CAP / TRIGGER_CAP / RISK_CAP = 10,800 / 10,200 / 56,100), for the real A1 / B1 / C2.
    function budgetHookConfig() internal pure virtual returns (HookConfig memory c) {
        c = defaultHookConfig();
        c.oracleGas = GasBudget.ORACLE_CAP;
        c.triggerGas = GasBudget.TRIGGER_CAP;
        c.riskGas = GasBudget.RISK_CAP;
    }

    /// @notice Deploys everything with CuratedHook, registers `strategy`, initializes and seeds the pool.
    function deployAll() internal virtual override {
        deployCuratedHookStack();
        curatedHook.registerStrategyManager(address(strategy));
        initEthUsdcPool(hook, TickMath.getSqrtPriceAtTick(START_TICK));
        setOraclePrice(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)));
        strategyModifyLiquidity(SEED_TICK_LOWER, SEED_TICK_UPPER, int256(uint256(SEED_LIQUIDITY)), bytes32(0));
    }

    /// @notice The registered strategy adds (delta > 0) or removes (< 0) liquidity on `key` via its unlock callback.
    function strategyModifyLiquidity(int24 tickLower, int24 tickUpper, int256 liquidityDelta, bytes32 salt)
        internal
        virtual
        returns (BalanceDelta)
    {
        return strategy.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: liquidityDelta, salt: salt
            })
        );
    }

    /// @notice Everything up to (not including) strategy registration and pool initialization.
    function deployCuratedHookStack() internal virtual {
        deployManagerAndRouters();
        deployUsdc();
        deployOracle();
        createActors();
        mockTrigger = new MockToxicityTrigger();
        mockRisk = new MockRiskEngine();
        _prewarmMockRisk();
        strategy = new MockLiquidityStrategy(manager);
        vm.deal(address(strategy), ACTOR_ETH);
        usdc.mint(address(strategy), ACTOR_USDC);
        strategyViews = new MockStrategyManager(IERC20(address(usdc)));
        vm.label(address(mockTrigger), "Trigger");
        vm.label(address(mockRisk), "RiskEngine");
        vm.label(address(strategy), "StrategyManager");
        curatedHook = CuratedHook(deployV1Hook(_hookInitCode()));
        hook = curatedHook;
        vm.label(address(curatedHook), "CuratedHook");
    }

    /// @notice CuratedHook(manager, admin = this, USDC, oracle, trigger, risk, defaultHookConfig()).
    function _hookInitCode() internal view virtual override returns (bytes memory) {
        return abi.encodePacked(
            type(CuratedHook).creationCode,
            abi.encode(
                manager,
                address(this),
                Currency.wrap(address(usdc)),
                IPriceOracle(address(oracle)),
                IToxicityTrigger(address(mockTrigger)),
                IRiskEngine(address(mockRisk)),
                defaultHookConfig()
            )
        );
    }

    /// @dev One recordSwap with every stored field non-zero, so the swaps the tests make rewrite non-zero slots (as a
    ///      RiskEngine in steady state does) instead of paying zero → non-zero writes the 60k mock cap can't cover.
    function _prewarmMockRisk() internal {
        mockRisk.recordSwap(
            SwapRecord({
                zeroForOne: true,
                amount0: -1,
                amount1: 1,
                feePips: 1,
                multiplierWad: 1,
                flagged: true,
                oraclePrice: 1,
                oracleAge: 1,
                sqrtPriceX96After: 1,
                tickAfter: 1,
                feeReason: 1
            })
        );
    }
}
