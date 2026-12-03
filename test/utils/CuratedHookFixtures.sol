// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {MockToxicityTrigger} from "../mocks/MockToxicityTrigger.sol";
import {Fixtures} from "./Fixtures.sol";

/// @title CuratedHookFixtures — Fixtures with the real CuratedHook behind the pool (lane D)
/// @notice Deploys the T0.3 stack, mock trigger / RiskEngine / StrategyManager, and CuratedHook at a mined v1-flag
///         address (admin = this test), registers the strategy, initializes the ETH/USDC pool and seeds liquidity.
/// @dev Liquidity is seeded by `lp` through the router while the liquidity gate is a stub (D1). D2 switches the seed to
///      the strategy's unlock path.
abstract contract CuratedHookFixtures is Fixtures {
    CuratedHook internal curatedHook;
    MockToxicityTrigger internal mockTrigger;
    MockRiskEngine internal mockRisk;
    MockStrategyManager internal strategy;

    /// @notice Default HookConfig (ARCHITECTURE §12): base 3000 pips, fees clamped to [2400, 6000] (0.8x–2x),
    ///         k = 2.0, oracle alert 330 s < hard max 360 s, gas caps 12k / 11k / 73k (budget caps; D5 sets the final
    ///         ones), pool-vs-oracle alert at 10 bps.
    function defaultHookConfig() internal pure virtual returns (HookConfig memory) {
        return HookConfig({
            baseFee: 3000,
            minFee: 2400,
            maxFee: 6000,
            maxMultiplierWad: 2e18,
            oracleAlertAge: 330,
            maxOracleAge: 360,
            oracleGas: 12_000,
            triggerGas: 11_000,
            riskGas: 73_000,
            maxPoolOracleDeviationBps: 10
        });
    }

    /// @notice Deploys everything with CuratedHook, registers `strategy`, initializes and seeds the pool.
    function deployAll() internal virtual override {
        deployCuratedHookStack();
        curatedHook.registerStrategyManager(address(strategy));
        initEthUsdcPool(hook, TickMath.getSqrtPriceAtTick(START_TICK));
        setOraclePrice(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)));
        addLiquidity(lp, SEED_TICK_LOWER, SEED_TICK_UPPER, int256(uint256(SEED_LIQUIDITY)), bytes32(0));
    }

    /// @notice Everything up to (not including) strategy registration and pool initialization.
    function deployCuratedHookStack() internal virtual {
        deployManagerAndRouters();
        deployUsdc();
        deployOracle();
        createActors();
        mockTrigger = new MockToxicityTrigger();
        mockRisk = new MockRiskEngine();
        strategy = new MockStrategyManager(IERC20(address(usdc)));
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
