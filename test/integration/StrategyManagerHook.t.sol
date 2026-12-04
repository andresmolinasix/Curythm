// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";

import {StrategyManager} from "../../src/StrategyManager.sol";
import {Position} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";

/// @notice E1 against the real PoolManager and CuratedHook: the only add/remove path, idle accounting, the RiskEngine
///         push, and the pool-vs-oracle guard on every add (T25, T6).
contract StrategyManagerHookTest is StrategyManagerFixtures {
    using StateLibrary for IPoolManager;

    function setUp() public {
        deployAll();
        fundIdle(FUND_ETH, FUND_USDC);
    }

    // ================================================================== add / remove

    function test_add_viaUnlockCallback_updatesPositionIdleAndPool() public {
        BalanceDelta d = addRange();
        assertLt(d.amount0(), 0, "paid ETH");
        assertLt(d.amount1(), 0, "paid USDC");

        Position memory p = sm.activePosition();
        assertEq(p.tickLower, RANGE_LOWER);
        assertEq(p.tickUpper, RANGE_UPPER);
        assertEq(p.liquidity, RANGE_LIQUIDITY);
        assertEq(p.salt, sm.POSITION_SALT());

        assertEq(sm.idleEth(), FUND_ETH - uint256(int256(-d.amount0())));
        assertEq(sm.idleUsdc(), FUND_USDC - uint256(int256(-d.amount1())));
        _assertBalancesMatchIdle();

        (uint128 liq,,) = manager.getPositionInfo(poolId, address(sm), RANGE_LOWER, RANGE_UPPER, sm.POSITION_SALT());
        assertEq(liq, RANGE_LIQUIDITY, "pool position owned by the strategy");
    }

    function test_add_sameRangeTwice_accumulates() public {
        addRange();
        addRange();
        assertEq(sm.activePosition().liquidity, 2 * RANGE_LIQUIDITY);
        _assertBalancesMatchIdle();
    }

    function test_remove_partialThenFull_returnsTokensToIdle() public {
        addRange();
        BalanceDelta d = sm.exposed_removeLiquidity(RANGE_LIQUIDITY / 2);
        assertGt(d.amount0(), 0);
        assertGt(d.amount1(), 0);
        assertEq(sm.activePosition().liquidity, RANGE_LIQUIDITY - RANGE_LIQUIDITY / 2);
        _assertBalancesMatchIdle();

        sm.exposed_removeLiquidity(RANGE_LIQUIDITY - RANGE_LIQUIDITY / 2);
        Position memory p = sm.activePosition();
        assertEq(p.liquidity, 0);
        assertEq(p.tickLower, 0);
        assertEq(p.tickUpper, 0);
        assertEq(p.salt, bytes32(0));
        _assertBalancesMatchIdle();
        // Rounding favours the pool: at most a few wei lost per round trip.
        assertApproxEqAbs(sm.idleEth(), FUND_ETH, 4);
        assertApproxEqAbs(sm.idleUsdc(), FUND_USDC, 4);
    }

    /// @notice After a remove the active range is free again: a different range can be added.
    function test_add_newRangeAfterFullRemove() public {
        addRange();
        sm.exposed_removeLiquidity(RANGE_LIQUIDITY);
        sm.exposed_addLiquidity(RANGE_LOWER - 600, RANGE_UPPER + 600, RANGE_LIQUIDITY);
        assertEq(sm.activePosition().tickLower, RANGE_LOWER - 600);
    }

    /// @notice Swap fees are credited to idle balances when the position is removed.
    function test_remove_collectsSwapFeesIntoIdle() public {
        addRange();
        swap(alice, true, -0.05 ether);
        swap(alice, false, -100e6);
        uint256 e0 = sm.idleEth();
        uint256 u0 = sm.idleUsdc();
        BalanceDelta d = sm.exposed_removeLiquidity(RANGE_LIQUIDITY);
        (uint256 p0, uint256 p1) = LPMath.amountsRaw(poolSqrtPrice(), RANGE_LOWER, RANGE_UPPER, RANGE_LIQUIDITY);
        assertGt(uint256(int256(d.amount0())), p0, "ETH fees on top of principal");
        assertGt(uint256(int256(d.amount1())), p1, "USDC fees on top of principal");
        assertEq(sm.idleEth(), e0 + uint256(int256(d.amount0())));
        assertEq(sm.idleUsdc(), u0 + uint256(int256(d.amount1())));
        _assertBalancesMatchIdle();
    }

    function test_add_pushesPositionToRiskEngine() public {
        addRange();
        Position memory p = mockRisk.position();
        assertEq(p.tickLower, RANGE_LOWER);
        assertEq(p.tickUpper, RANGE_UPPER);
        assertEq(p.liquidity, RANGE_LIQUIDITY);
        assertEq(mockRisk.idleEth(), sm.idleEth());
    }

    function test_remove_pushesPositionToRiskEngine() public {
        addRange();
        sm.exposed_removeLiquidity(RANGE_LIQUIDITY);
        assertEq(mockRisk.position().liquidity, 0);
        assertEq(mockRisk.idleEth(), sm.idleEth());
    }

    // ================================================================== only path

    /// @notice A third party (here through the v4 router) can't add to the pool: the hook gate rejects it.
    function test_onlyPath_directModifyLiquidityReverts() public {
        _expectGateRevert(IHooks.beforeAddLiquidity.selector, address(lpRouter));
        addLiquidity(bob, RANGE_LOWER, RANGE_UPPER, 1e15, sm.POSITION_SALT());
    }

    /// @notice Nor remove, even the strategy's own salt (positions are keyed by owner, and the gate rejects first).
    function test_onlyPath_directRemoveReverts() public {
        addRange();
        _expectGateRevert(IHooks.beforeRemoveLiquidity.selector, address(lpRouter));
        addLiquidity(bob, RANGE_LOWER, RANGE_UPPER, -1e15, sm.POSITION_SALT());
    }

    function test_unlockCallback_revertsForNonPoolManager() public {
        vm.expectRevert(abi.encodeWithSelector(IStrategyManager.StrategyManager__NotPoolManager.selector, alice));
        vm.prank(alice);
        sm.unlockCallback(abi.encode(RANGE_LOWER, RANGE_UPPER, int256(1e15)));
    }

    /// @notice The PoolManager itself can't drive the callback outside an unlock the strategy started.
    function test_unlockCallback_revertsForUnlockNotStartedByStrategy() public {
        vm.expectRevert(StrategyManager.StrategyManager__UnexpectedUnlock.selector);
        vm.prank(address(manager));
        sm.unlockCallback(abi.encode(RANGE_LOWER, RANGE_UPPER, int256(-1e15)));
    }

    // ================================================================== add / remove input checks

    function test_add_revertsZeroLiquidity() public {
        vm.expectRevert(abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidLiquidity.selector, 0));
        sm.exposed_addLiquidity(RANGE_LOWER, RANGE_UPPER, 0);
    }

    function test_add_revertsInvalidTicks() public {
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidRange.selector, RANGE_UPPER, RANGE_LOWER)
        );
        sm.exposed_addLiquidity(RANGE_UPPER, RANGE_LOWER, RANGE_LIQUIDITY);

        int24 below = TickMath.MIN_TICK - 1;
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidRange.selector, below, RANGE_UPPER)
        );
        sm.exposed_addLiquidity(below, RANGE_UPPER, RANGE_LIQUIDITY);

        int24 above = TickMath.MAX_TICK + 1;
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidRange.selector, RANGE_LOWER, above)
        );
        sm.exposed_addLiquidity(RANGE_LOWER, above, RANGE_LIQUIDITY);
    }

    /// @notice Single active range: while one is active, an add on any other range reverts.
    function test_add_revertsOtherRangeWhileActive() public {
        addRange();
        vm.expectRevert(
            abi.encodeWithSelector(
                StrategyManager.StrategyManager__InvalidRange.selector, RANGE_LOWER - 60, RANGE_UPPER
            )
        );
        sm.exposed_addLiquidity(RANGE_LOWER - 60, RANGE_UPPER, RANGE_LIQUIDITY);
        vm.expectRevert(
            abi.encodeWithSelector(
                StrategyManager.StrategyManager__InvalidRange.selector, RANGE_LOWER, RANGE_UPPER + 60
            )
        );
        sm.exposed_addLiquidity(RANGE_LOWER, RANGE_UPPER + 60, RANGE_LIQUIDITY);
    }

    function test_remove_revertsZeroOrAboveActive() public {
        addRange();
        vm.expectRevert(abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidLiquidity.selector, 0));
        sm.exposed_removeLiquidity(0);
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__InvalidLiquidity.selector, RANGE_LIQUIDITY + 1)
        );
        sm.exposed_removeLiquidity(RANGE_LIQUIDITY + 1);
    }

    /// @notice A range above the price needs only ETH: more than idle ETH reverts.
    function test_add_revertsInsufficientIdleEth() public {
        vm.expectPartialRevert(StrategyManager.StrategyManager__InsufficientIdleEth.selector);
        sm.exposed_addLiquidity(START_TICK + 600, START_TICK + 1200, 1e20);
    }

    /// @notice A range below the price needs only USDC: more than idle USDC reverts.
    function test_add_revertsInsufficientIdleUsdc() public {
        vm.expectPartialRevert(IStrategyManager.StrategyManager__InsufficientIdleUsdc.selector);
        sm.exposed_addLiquidity(START_TICK - 1200, START_TICK - 600, 1e20);
    }

    /// @notice Only the PoolManager may send native ETH (idle accounting ignores direct transfers anyway).
    function test_receive_rejectsEthFromOthers() public {
        vm.deal(alice, 1 ether);
        vm.expectRevert(abi.encodeWithSelector(StrategyManager.StrategyManager__UnexpectedEth.selector, alice));
        vm.prank(alice);
        (bool ok,) = address(sm).call{value: 1 ether}("");
        ok;
    }

    // ================================================================== guard on every add

    /// @notice Bound boundary: deviation == bound passes, bound − 1 reverts with the exact arguments.
    function test_add_guardBoundary() public {
        setOracleOffsetBps(120);
        uint160 sp = poolSqrtPrice();
        uint256 dev = sm.exposed_deviationBps(sp, oracleSqrtPrice());
        assertGt(dev, 100);
        assertLt(dev, 500);

        setDeviationBound(dev - 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IStrategyManager.StrategyManager__PoolOracleDeviation.selector,
                LPMath.priceWadFromSqrtPriceX96(sp),
                oraclePrice(),
                dev - 1
            )
        );
        addRange();

        setDeviationBound(dev);
        addRange();
        assertEq(sm.activePosition().liquidity, RANGE_LIQUIDITY);
    }

    /// @notice The guard runs on every add, not only the first: a later add at a deviated pool price reverts.
    function test_add_laterAddRevertsOutsideGuard() public {
        addRange();
        setOracleOffsetBps(-150);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__PoolOracleDeviation.selector);
        addRange();
    }

    function test_add_revertsWhenOracleStale() public {
        vm.warp(block.timestamp + 361);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        addRange();
    }

    function test_add_revertsWhileHeld() public {
        heldOracle.setHeldSince(block.timestamp);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        addRange();
    }

    /// @notice Removals are not guarded: pull and exit must work with a stale, held or deviated oracle.
    function test_remove_notGuarded() public {
        addRange();
        heldOracle.setHeldSince(block.timestamp);
        setOracleOffsetBps(300);
        vm.warp(block.timestamp + 10_000);
        sm.exposed_removeLiquidity(RANGE_LIQUIDITY);
        assertEq(sm.activePosition().liquidity, 0);
    }

    // ================================================================== helpers

    function _assertBalancesMatchIdle() internal view {
        assertEq(address(sm).balance, sm.idleEth(), "ETH balance == idleEth");
        assertEq(usdc.balanceOf(address(sm)), sm.idleUsdc(), "USDC balance == idleUsdc");
    }

    /// @dev v4 wraps hook reverts: WrappedError(hook, callback selector, NotStrategyManager(sender), HookCallFailed()).
    function _expectGateRevert(bytes4 callback, address sender) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(curatedHook),
                callback,
                abi.encodeWithSelector(ICuratedHook.CuratedHook__NotStrategyManager.selector, sender),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
    }
}

/// @notice T25: the pool starts at a manipulated price (a wrong initial price, or an empty pool swapped away from the
///         oracle before any liquidity). The strategy's first add reverts, so a wrong price never receives liquidity.
contract StrategyManagerInitFrontRunTest is StrategyManagerFixtures {
    function setUp() public {
        // Pool initialized 600 ticks (≈ 6.2 %) above the oracle price.
        deployWithPoolAt(TickMath.getSqrtPriceAtTick(START_TICK + 600));
        fundIdle(FUND_ETH, FUND_USDC);
    }

    function test_firstAdd_revertsOutsideGuard() public {
        uint160 sp = poolSqrtPrice();
        vm.expectRevert(
            abi.encodeWithSelector(
                IStrategyManager.StrategyManager__PoolOracleDeviation.selector,
                LPMath.priceWadFromSqrtPriceX96(sp),
                oraclePrice(),
                100
            )
        );
        addRange();
        assertEq(sm.activePosition().liquidity, 0);
    }

    /// @notice An empty pool costs nothing to move: a swap with no liquidity jumps to the price limit. The pool is
    ///         brought back to the oracle price, then pushed away again by a free swap; the first add still reverts.
    function test_firstAdd_revertsAfterFreeSwapOnEmptyPool() public {
        swap(alice, true, -1 ether, TickMath.getSqrtPriceAtTick(START_TICK), "");
        sm.exposed_addLiquidity(RANGE_LOWER, RANGE_UPPER, 1); // at the oracle price: passes
        sm.exposed_removeLiquidity(1);
        swap(alice, false, -1e6, TickMath.getSqrtPriceAtTick(START_TICK + 3000), "");
        vm.expectPartialRevert(IStrategyManager.StrategyManager__PoolOracleDeviation.selector);
        addRange();
    }
}
