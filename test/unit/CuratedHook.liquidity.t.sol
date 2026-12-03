// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";

import {MockLiquidityStrategy} from "../mocks/MockLiquidityStrategy.sol";
import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";

/// @notice D2: the liquidity gate. Only the registered StrategyManager, calling the PoolManager inside its own unlock
///         callback, may add or remove liquidity (ARCHITECTURE §3, §4, §11: no third-party or JIT liquidity).
contract CuratedHookLiquidityTest is CuratedHookFixtures {
    using StateLibrary for IPoolManager;

    bytes32 internal constant SALT = bytes32(uint256(7));
    int256 internal constant DELTA = 1e15;

    function setUp() public {
        deployAll(); // seeds SEED_LIQUIDITY through the strategy
    }

    // ================================================================== third parties are rejected

    function test_addLiquidity_revertsForThirdParty_viaRouter() public {
        _expectGateRevert(IHooks.beforeAddLiquidity.selector, address(lpRouter));
        addLiquidity(bob, SEED_TICK_LOWER, SEED_TICK_UPPER, DELTA, SALT);
    }

    /// @notice Removal through a router is rejected too, whoever asks (the router is the PoolManager's caller).
    function test_removeLiquidity_revertsForThirdParty_viaRouter() public {
        _expectGateRevert(IHooks.beforeRemoveLiquidity.selector, address(lpRouter));
        addLiquidity(lp, SEED_TICK_LOWER, SEED_TICK_UPPER, -DELTA, bytes32(0));
    }

    /// @notice A second, unregistered strategy contract calling the PoolManager itself is rejected (add and remove).
    function test_addLiquidity_revertsForUnregisteredStrategy() public {
        MockLiquidityStrategy other = new MockLiquidityStrategy(manager);
        vm.deal(address(other), 100 ether);
        usdc.mint(address(other), 1_000_000e6);

        _expectGateRevert(IHooks.beforeAddLiquidity.selector, address(other));
        other.modifyLiquidity(key, _params(DELTA, SALT));

        _expectGateRevert(IHooks.beforeRemoveLiquidity.selector, address(other));
        other.modifyLiquidity(key, _params(-DELTA, bytes32(0)));
    }

    /// @notice Any sender other than the strategy is rejected; the strategy passes (callbacks called as the PM).
    function testFuzz_gate_beforeAddAndRemove(address sender) public {
        ModifyLiquidityParams memory add = _params(DELTA, SALT);
        ModifyLiquidityParams memory remove = _params(-DELTA, SALT);
        vm.startPrank(address(manager));
        if (sender != address(strategy)) {
            vm.expectRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__NotStrategyManager.selector, sender));
            curatedHook.beforeAddLiquidity(sender, key, add, "");
            vm.expectRevert(abi.encodeWithSelector(ICuratedHook.CuratedHook__NotStrategyManager.selector, sender));
            curatedHook.beforeRemoveLiquidity(sender, key, remove, "");
        } else {
            assertEq(curatedHook.beforeAddLiquidity(sender, key, add, ""), IHooks.beforeAddLiquidity.selector);
            assertEq(curatedHook.beforeRemoveLiquidity(sender, key, remove, ""), IHooks.beforeRemoveLiquidity.selector);
        }
        vm.stopPrank();
    }

    // ================================================================== the strategy succeeds

    /// @notice The strategy adds and removes through its unlock callback; the position is the strategy's and the
    ///         tokens move between the strategy and the PoolManager.
    function test_strategy_addsAndRemoves_viaUnlockCallback() public {
        uint256 eth0 = address(strategy).balance;
        uint256 usdc0 = usdc.balanceOf(address(strategy));

        BalanceDelta added = strategyModifyLiquidity(SEED_TICK_LOWER, SEED_TICK_UPPER, DELTA, SALT);
        assertLt(added.amount0(), 0, "paid ETH");
        assertLt(added.amount1(), 0, "paid USDC");
        assertEq(address(strategy).balance, eth0 - uint256(int256(-added.amount0())));
        assertEq(usdc.balanceOf(address(strategy)), usdc0 - uint256(int256(-added.amount1())));
        (uint128 owned,,) = manager.getPositionInfo(poolId, address(strategy), SEED_TICK_LOWER, SEED_TICK_UPPER, SALT);
        assertEq(owned, uint128(uint256(DELTA)), "position owned by the strategy");
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY + uint128(uint256(DELTA)));

        BalanceDelta removed = strategyModifyLiquidity(SEED_TICK_LOWER, SEED_TICK_UPPER, -DELTA, SALT);
        assertGt(removed.amount0(), 0, "ETH back");
        assertGt(removed.amount1(), 0, "USDC back");
        (owned,,) = manager.getPositionInfo(poolId, address(strategy), SEED_TICK_LOWER, SEED_TICK_UPPER, SALT);
        assertEq(owned, 0);
        assertEq(manager.getLiquidity(poolId), SEED_LIQUIDITY);
        assertApproxEqAbs(address(strategy).balance, eth0, 2, "round trip loses at most rounding");
        assertApproxEqAbs(usdc.balanceOf(address(strategy)), usdc0, 2);
    }

    /// @notice The seed is the strategy's; swaps work on it and the strategy collects the fees when it removes.
    function test_seededByStrategy_swapThenStrategyRemovesWithFees() public {
        (uint128 seeded,,) =
            manager.getPositionInfo(poolId, address(strategy), SEED_TICK_LOWER, SEED_TICK_UPPER, bytes32(0));
        assertEq(seeded, SEED_LIQUIDITY, "deployAll seeded through the strategy");

        swap(alice, true, -1 ether);
        swap(bob, false, -3000e6);

        uint256 eth0 = address(strategy).balance;
        BalanceDelta removed =
            strategyModifyLiquidity(SEED_TICK_LOWER, SEED_TICK_UPPER, -int256(uint256(SEED_LIQUIDITY)), bytes32(0));
        assertGt(removed.amount0(), 0);
        assertGt(removed.amount1(), 0);
        assertEq(address(strategy).balance, eth0 + uint256(int256(removed.amount0())));
        assertEq(manager.getLiquidity(poolId), 0, "pool empty");
    }

    // ================================================================== helpers

    function _params(int256 delta, bytes32 salt) internal pure returns (ModifyLiquidityParams memory) {
        return ModifyLiquidityParams({
            tickLower: SEED_TICK_LOWER, tickUpper: SEED_TICK_UPPER, liquidityDelta: delta, salt: salt
        });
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
