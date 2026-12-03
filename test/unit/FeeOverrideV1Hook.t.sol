// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {BalanceDelta, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

import {FeeOverrideV1Hook} from "../mocks/FeeOverrideV1Hook.sol";
import {V1_FLAGS} from "../mocks/NoOpV1Hook.sol";
import {HookMiner} from "../utils/HookMiner.sol";

/// @notice Unit tests for the FeeOverrideV1Hook mock: permissions, fee storage, and each callback's return values.
///         End-to-end charging through the PoolManager is fuzzed in test/unit/Fixtures.t.sol.
contract FeeOverrideV1HookTest is Test {
    IPoolManager internal manager;
    FeeOverrideV1Hook internal hook;
    PoolKey internal key;

    function setUp() public {
        manager = IPoolManager(deployCode("PoolManager.sol:PoolManager", abi.encode(address(this))));
        bytes memory initCode =
            abi.encodePacked(type(FeeOverrideV1Hook).creationCode, abi.encode(manager, uint24(3000)));
        (address expected, bytes32 salt) = HookMiner.find(address(this), V1_FLAGS, initCode, 200_000);
        hook = new FeeOverrideV1Hook{salt: salt}(manager, 3000);
        assertEq(address(hook), expected);
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(1)),
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
    }

    function test_permissions_areExactlyV1() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.beforeInitialize && p.afterInitialize && p.beforeAddLiquidity && p.beforeRemoveLiquidity);
        assertTrue(p.beforeSwap && p.afterSwap);
        assertFalse(p.afterAddLiquidity || p.afterRemoveLiquidity || p.beforeDonate || p.afterDonate);
        assertFalse(p.beforeSwapReturnDelta || p.afterSwapReturnDelta);
        assertFalse(p.afterAddLiquidityReturnDelta || p.afterRemoveLiquidityReturnDelta);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, V1_FLAGS);
    }

    function test_constructor_setsInitialFee() public view {
        assertEq(hook.fee(), 3000);
    }

    function testFuzz_setFee(uint24 newFee) public {
        vm.expectEmit(address(hook));
        emit FeeOverrideV1Hook.FeeSet(newFee);
        hook.setFee(newFee);
        assertEq(hook.fee(), newFee);
    }

    function testFuzz_beforeSwap_returnsFeeWithOverrideFlag(uint24 newFee) public {
        newFee = uint24(bound(newFee, 0, LPFeeLibrary.MAX_LP_FEE));
        hook.setFee(newFee);
        vm.prank(address(manager));
        (bytes4 sel, BeforeSwapDelta delta, uint24 feeOut) = hook.beforeSwap(address(this), key, _swapParams(), "");
        assertEq(sel, IHooks.beforeSwap.selector);
        assertEq(BeforeSwapDelta.unwrap(delta), BeforeSwapDelta.unwrap(BeforeSwapDeltaLibrary.ZERO_DELTA));
        assertTrue(LPFeeLibrary.isOverride(feeOut), "override flag set");
        assertEq(LPFeeLibrary.removeOverrideFlag(feeOut), newFee);
    }

    function test_noOpCallbacks_returnSelectors() public {
        ModifyLiquidityParams memory mp =
            ModifyLiquidityParams({tickLower: -60, tickUpper: 60, liquidityDelta: 1, salt: bytes32(0)});
        vm.startPrank(address(manager));
        assertEq(hook.beforeInitialize(address(this), key, 1 << 96), IHooks.beforeInitialize.selector);
        assertEq(hook.afterInitialize(address(this), key, 1 << 96, 0), IHooks.afterInitialize.selector);
        assertEq(hook.beforeAddLiquidity(address(this), key, mp, ""), IHooks.beforeAddLiquidity.selector);
        assertEq(hook.beforeRemoveLiquidity(address(this), key, mp, ""), IHooks.beforeRemoveLiquidity.selector);
        BalanceDelta bd = toBalanceDelta(-1, 1);
        (bytes4 sel, int128 hookDelta) = hook.afterSwap(address(this), key, _swapParams(), bd, "");
        assertEq(sel, IHooks.afterSwap.selector);
        assertEq(hookDelta, 0);
        vm.stopPrank();
    }

    function test_callbacks_onlyPoolManager() public {
        vm.expectRevert(BaseHook.NotPoolManager.selector);
        hook.beforeSwap(address(this), key, _swapParams(), "");
    }

    function _swapParams() internal pure returns (SwapParams memory) {
        return SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: 1});
    }
}
