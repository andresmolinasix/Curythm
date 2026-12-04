// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Vm} from "forge-std/Vm.sol";

import {StrategyManager} from "../../src/StrategyManager.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {StrategyMath} from "../../src/libraries/StrategyMath.sol";

import {RecentreBase} from "../integration/StrategyManagerRecentre.t.sol";
import {LaxSwapAdapter} from "../utils/TestSwapAdapters.sol";

/// @notice E2 unit cases: the repriced add's own checks, the rebalance's idle checks and no-swap path, the USDC → ETH
///         direction's adapter and slippage checks, and StrategyMath edge cases.
contract StrategyManagerRecentreUnitTest is RecentreBase {
    function setUp() public {
        _setUpBand();
    }

    // ------------------------------------------------------------------ _addLiquidityRepriced

    function test_addRepriced_revertsOnZeroLiquidity() public {
        sm.exposed_removeLiquidity(sm.activePosition().liquidity);
        vm.expectRevert(abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidLiquidity.selector, 0));
        sm.exposed_addLiquidityRepriced(bandLower, bandUpper, 0);
    }

    /// @notice Only into the empty pool: with a position active it reverts.
    function test_addRepriced_revertsWhenPositionActive() public {
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidRange.selector, bandLower, bandUpper)
        );
        sm.exposed_addLiquidityRepriced(bandLower, bandUpper, 1e12);
    }

    function test_addRepriced_revertsOnInvalidRange() public {
        sm.exposed_removeLiquidity(sm.activePosition().liquidity);
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidRange.selector, bandUpper, bandLower)
        );
        sm.exposed_addLiquidityRepriced(bandUpper, bandLower, 1e12);
        int24 below = TickMath.MIN_TICK - 60;
        vm.expectRevert(abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidRange.selector, below, 0));
        sm.exposed_addLiquidityRepriced(below, 0, 1e12);
    }

    /// @notice The reprice runs inside the add's unlock: the pool ends at the signed oracle price.
    function test_addRepriced_movesEmptyPoolToOracle() public {
        sm.exposed_removeLiquidity(sm.activePosition().liquidity);
        setOraclePrice(2000e18);
        (int24 tl, int24 tu) = sm.targetRange();
        sm.exposed_addLiquidityRepriced(tl, tu, 1e12);
        assertEq(poolSqrtPrice(), oracleSqrtPrice());
        sm.totalNav(); // guard passes
    }

    // ------------------------------------------------------------------ RecentreLib.rebalance

    function test_rebalance_noSwapWhenNothingToSplit() public {
        (uint256 sin, uint256 sout, uint256 e, uint256 u) = sm.exposed_rebalance(bandLower, bandUpper, 0, 0);
        assertEq(sin + sout + e + u, 0);
    }

    function test_rebalance_revertsBeyondIdle() public {
        uint256 idleEth = sm.idleEth();
        vm.expectRevert(); // InsufficientIdleEth: the ETH → USDC leg would sell more than idle ETH
        sm.exposed_rebalance(bandLower, bandUpper, idleEth * 10, 0);
        uint256 idleUsdc = sm.idleUsdc();
        vm.expectPartialRevert(IStrategyManager.StrategyManager__InsufficientIdleUsdc.selector);
        sm.exposed_rebalance(bandLower, bandUpper, 0, idleUsdc * 10);
    }

    // ------------------------------------------------------------------ USDC → ETH leg (rally above the band)

    function test_recentre_rally_revertsOnSlippage() public {
        _moveTo(4300e18);
        _wireAdapter(address(new LaxSwapAdapter()));
        _setAdapterPrice(4300e18, 100);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        _recentre();
    }

    /// @notice No RiskEngine on the hook (unbound): the re-centre still runs, with nothing to report.
    function test_recentre_noRiskEngine_noHedgeIntent() public {
        _crashTo1670();
        vm.mockCall(
            address(curatedHook), abi.encodeWithSelector(ICuratedHook.riskEngine.selector), abi.encode(address(0))
        );
        vm.recordLogs();
        _recentre();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(sm)) {
                assertTrue(logs[i].topics[0] != ICuratedEvents.HedgeIntentRaised.selector);
            }
        }
        assertGt(sm.activePosition().liquidity, 0);
    }

    // ------------------------------------------------------------------ StrategyMath edge cases

    /// @notice An ETH surplus worth less than 1 wei at the price gives no swap.
    function test_rebalanceSwap_dustSurplusNoSwap() public pure {
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(0);
        (bool dir, uint256 swapIn, uint256 minOut) = StrategyMath.rebalanceSwap(sqrtP, 1e31, -600, 600, 1, 0, 50, 0);
        assertFalse(dir);
        assertEq(swapIn + minOut, 0);
    }

    function test_liquidityFor_zeroAmounts() public pure {
        uint160 inside = TickMath.getSqrtPriceAtTick(0);
        assertEq(StrategyMath.liquidityFor(inside, -600, 600, 0, 0), 0);
        assertEq(StrategyMath.liquidityFor(inside, -600, 600, 1e18, 0), 0, "in range: both tokens needed");
        uint160 below = TickMath.getSqrtPriceAtTick(-1200);
        assertGt(StrategyMath.liquidityFor(below, -600, 600, 1e18, 0), 0, "below the range: ETH only");
        uint160 above = TickMath.getSqrtPriceAtTick(1200);
        assertGt(StrategyMath.liquidityFor(above, -600, 600, 0, 1e18), 0, "above the range: USDC only");
    }

    function test_inEdgeZone_zeroBuffer() public pure {
        assertFalse(StrategyMath.inEdgeZone(TickMath.getSqrtPriceAtTick(-599), -600, 600, 0));
    }
}
