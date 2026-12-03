// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {MockLiquidityStrategy} from "../mocks/MockLiquidityStrategy.sol";
import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {MockToxicityTrigger} from "../mocks/MockToxicityTrigger.sol";
import {Fixtures} from "./Fixtures.sol";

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
    ///         Gas caps are generous (50k / 50k / 500k): the mocks keep unpacked state (MockPriceOracle.read touches
    ///         7 cold slots ≈ 15k; MockRiskEngine.recordSwap stores the whole SwapRecord, zero → non-zero on the first
    ///         swap), unlike the real A1/B1/C2 contracts the budget caps (12k / 11k / 73k, D5) are sized
    ///         for. Tests with the real contracts set `budgetHookConfig()`.
    function defaultHookConfig() internal pure virtual returns (HookConfig memory) {
        return HookConfig({
            baseFee: 3000,
            minFee: 2400,
            maxFee: 6000,
            maxMultiplierWad: 2e18,
            oracleAlertAge: 330,
            maxOracleAge: 360,
            oracleGas: 50_000,
            triggerGas: 50_000,
            riskGas: 500_000,
            maxPoolOracleDeviationBps: 10
        });
    }

    /// @notice The default config with the budget gas caps of ARCHITECTURE §12 (12k / 11k / 73k), for the real
    ///         A1 / B1 / C2 contracts. D5 sets the final caps.
    function budgetHookConfig() internal pure virtual returns (HookConfig memory c) {
        c = defaultHookConfig();
        c.oracleGas = 12_000;
        c.triggerGas = 11_000;
        c.riskGas = 73_000;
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
}
