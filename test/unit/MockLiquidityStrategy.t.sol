// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {MockLiquidityStrategy} from "../mocks/MockLiquidityStrategy.sol";
import {Fixtures} from "../utils/Fixtures.sol";

/// @notice Unit tests for MockLiquidityStrategy on a hookless static-fee ETH/USDC pool: the callback is PoolManager-only,
///         and add / remove settle and take native ETH and USDC.
contract MockLiquidityStrategyTest is Fixtures {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    MockLiquidityStrategy internal mls;
    PoolKey internal plainKey;
    PoolId internal plainId;

    function setUp() public {
        deployManagerAndRouters();
        deployUsdc();
        mls = new MockLiquidityStrategy(manager);
        vm.deal(address(mls), 1000 ether);
        usdc.mint(address(mls), 10_000_000e6);
        plainKey = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(usdc)),
            fee: 3000,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(0))
        });
        plainId = plainKey.toId();
        manager.initialize(plainKey, TickMath.getSqrtPriceAtTick(START_TICK));
    }

    function test_unlockCallback_onlyPoolManager() public {
        vm.expectRevert(
            abi.encodeWithSelector(MockLiquidityStrategy.MockLiquidityStrategy__NotPoolManager.selector, address(this))
        );
        mls.unlockCallback(abi.encode(plainKey, _params(1e15)));
    }

    function test_manager() public view {
        assertEq(address(mls.manager()), address(manager));
    }

    /// @notice Add pays native ETH (settle with value) and USDC (sync + transfer + settle); remove takes both back.
    function testFuzz_addAndRemove_settlesAndTakesBothCurrencies(uint256 liquidity) public {
        liquidity = bound(liquidity, 1e9, 1e17);
        uint256 eth0 = address(mls).balance;
        uint256 usdc0 = usdc.balanceOf(address(mls));
        uint256 pmEth0 = address(manager).balance;

        BalanceDelta added = mls.modifyLiquidity(plainKey, _params(int256(liquidity)));
        assertLe(added.amount0(), 0);
        assertLe(added.amount1(), 0);
        assertEq(address(mls).balance, eth0 - uint256(int256(-added.amount0())), "ETH paid");
        assertEq(usdc.balanceOf(address(mls)), usdc0 - uint256(int256(-added.amount1())), "USDC paid");
        assertEq(address(manager).balance, pmEth0 + uint256(int256(-added.amount0())), "ETH in the PoolManager");
        assertEq(manager.getLiquidity(plainId), liquidity);

        BalanceDelta removed = mls.modifyLiquidity(plainKey, _params(-int256(liquidity)));
        assertGe(removed.amount0(), 0);
        assertGe(removed.amount1(), 0);
        assertEq(manager.getLiquidity(plainId), 0);
        // Round trip: each leg rounds against the LP by at most 1 unit per currency.
        assertApproxEqAbs(address(mls).balance, eth0, 1);
        assertApproxEqAbs(usdc.balanceOf(address(mls)), usdc0, 1);
    }

    function test_receive_acceptsEth() public {
        (bool ok,) = address(mls).call{value: 1 ether}("");
        assertTrue(ok);
    }

    function _params(int256 delta) internal pure returns (ModifyLiquidityParams memory) {
        return ModifyLiquidityParams({
            tickLower: SEED_TICK_LOWER, tickUpper: SEED_TICK_UPPER, liquidityDelta: delta, salt: bytes32(0)
        });
    }
}
