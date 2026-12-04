// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";

import {RECENTRE_METHOD_A, RangeConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {CuratedHookFixtures} from "./CuratedHookFixtures.sol";
import {HeldOracleDouble} from "./HeldOracleDouble.sol";
import {StrategyManagerHarness} from "./StrategyManagerHarness.sol";

/// @notice A code-bearing address standing in for the CuratedVault (E5) in `bindVault`; exposes `bufferTargetBps`.
contract VaultStub {
    uint256 public bufferTargetBps = 1500;

    function setBufferTargetBps(uint256 bps) external {
        bufferTargetBps = bps;
    }
}

/// @title StrategyManagerFixtures — the real CuratedHook and PoolManager with the E1 StrategyManager registered
/// @notice Deploys the hook stack (mock trigger and RiskEngine, HeldOracleDouble as the oracle), the
///         StrategyManagerHarness (admin = this test), registers it on the hook, initializes the pool at START_TICK
///         with the oracle at the same price, and binds a VaultStub. No liquidity is seeded: the first add is the
///         strategy's own (T25).
abstract contract StrategyManagerFixtures is CuratedHookFixtures {
    using StateLibrary for IPoolManager;

    /// @dev A centred band around START_TICK (≈ −4.7 % / +4.3 %), multiples of the tick spacing.
    int24 internal constant RANGE_LOWER = START_TICK - 480;
    int24 internal constant RANGE_UPPER = START_TICK + 420;
    /// @dev ≈ 0.37 ETH + ≈ 1,340 USDC at START_TICK.
    uint128 internal constant RANGE_LIQUIDITY = 1e15;
    uint256 internal constant FUND_ETH = 100 ether;
    uint256 internal constant FUND_USDC = 1_000_000e6;

    StrategyManagerHarness internal sm;
    HeldOracleDouble internal heldOracle;
    address internal smVault;

    function defaultRangeConfig() internal pure returns (RangeConfig memory) {
        return RangeConfig({
            widthBelowBps: 460,
            widthAboveBps: 430,
            edgeBufferBps: 50,
            edgeDwell: 300,
            method: RECENTRE_METHOD_A,
            maxSlippageBps: 50,
            maxPoolOracleDeviationBps: 100
        });
    }

    /// @dev The oracle is a HeldOracleDouble (MockPriceOracle + heldSince) until the A4 re-tag.
    function deployOracle() internal virtual override {
        heldOracle = new HeldOracleDouble();
        oracle = heldOracle;
        vm.label(address(oracle), "Oracle");
    }

    function deployAll() internal virtual override {
        deployWithPoolAt(TickMath.getSqrtPriceAtTick(START_TICK));
    }

    /// @notice Everything, with the pool initialized at `poolSqrtPriceX96` and the oracle at START_TICK's price.
    function deployWithPoolAt(uint160 poolSqrtPriceX96) internal {
        deployCuratedHookStack();
        sm = new StrategyManagerHarness(
            manager, ICuratedHook(address(curatedHook)), IERC20(address(usdc)), address(this), defaultRangeConfig()
        );
        vm.label(address(sm), "StrategyManagerE1");
        curatedHook.registerStrategyManager(address(sm));
        initEthUsdcPool(hook, poolSqrtPriceX96);
        setOraclePrice(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)));
        smVault = address(new VaultStub());
        vm.label(smVault, "Vault");
        sm.bindVault(smVault);
    }

    /// @notice Everything with the pool and the oracle both at `priceWad` (USDC per ETH, 1e18).
    function deployAtPrice(uint256 priceWad) internal {
        deployWithPoolAt(priceToSqrtPriceX96(priceWad));
        setOraclePrice(priceWad);
    }

    // ------------------------------------------------------------------ helpers

    /// @notice Credit idle balances: USDC through the vault's `onDeposit`, ETH through the harness.
    function fundIdle(uint256 ethAmount, uint256 usdcAmount) internal {
        if (usdcAmount != 0) {
            usdc.mint(address(sm), usdcAmount);
            vm.prank(smVault);
            sm.onDeposit(usdcAmount);
        }
        if (ethAmount != 0) {
            vm.deal(address(this), address(this).balance + ethAmount);
            sm.exposed_fundEth{value: ethAmount}();
        }
    }

    function addRange() internal returns (BalanceDelta) {
        return sm.exposed_addLiquidity(RANGE_LOWER, RANGE_UPPER, RANGE_LIQUIDITY);
    }

    function poolSqrtPrice() internal view returns (uint160 sqrtPriceX96) {
        (sqrtPriceX96,,,) = manager.getSlot0(poolId);
    }

    function oracleSqrtPrice() internal view returns (uint160) {
        return uint160(oracle.read().sqrtPriceX96);
    }

    function oraclePrice() internal view returns (uint256) {
        return oracle.read().price;
    }

    /// @notice Oracle at the current pool price × (10,000 + offsetBps) / 10,000, timestamp now.
    function setOracleOffsetBps(int256 offsetBps) internal {
        uint256 p = sqrtPriceX96ToPrice(poolSqrtPrice());
        setOraclePrice(Math.mulDiv(p, uint256(10_000 + offsetBps), 10_000));
    }

    /// @notice Set only `maxPoolOracleDeviationBps` (admin = this test before any handover).
    function setDeviationBound(uint256 bps) internal {
        RangeConfig memory c = sm.rangeConfig();
        c.maxPoolOracleDeviationBps = bps;
        sm.setRangeConfig(c);
    }

    /// @notice Oracle exactly at the pool price (same sqrtPriceX96, price derived from it), timestamp now.
    function anchorOracleToPool() internal {
        uint160 sp = poolSqrtPrice();
        oracle.setPrice(LPMath.priceWadFromSqrtPriceX96(sp), block.timestamp);
        oracle.setSqrtPrice(sp);
    }

    /// @notice The NAV the E1 rules give: principal via LPMath at the oracle sqrt price plus the uncollected fees, ETH
    ///         at the oracle price, USDC (1e6), rounded down. Fees come from `sm.uncollectedFees()`; the fee tests check
    ///         that view independently against what the PoolManager pays on collection.
    function expectedNav() internal view returns (uint256 positionValue, uint256 idleEthValue, uint256 total) {
        uint256 price = oraclePrice();
        if (sm.activePosition().liquidity != 0) {
            (uint256 a0, uint256 a1) = LPMath.amountsRaw(
                oracleSqrtPrice(),
                sm.activePosition().tickLower,
                sm.activePosition().tickUpper,
                sm.activePosition().liquidity
            );
            (uint256 f0, uint256 f1) = sm.uncollectedFees();
            positionValue = Math.mulDiv(a0 + f0, price, 1e30) + a1 + f1;
        }
        idleEthValue = Math.mulDiv(sm.idleEth(), price, 1e30);
        total = positionValue + idleEthValue + sm.idleUsdc();
    }
}
