// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";

/// @title FeeOverrideV1Hook
/// @notice Test hook with exactly the v1 permission set (ARCHITECTURE §4) whose `beforeSwap` returns a settable LP fee
///         with `OVERRIDE_FEE_FLAG`. All other callbacks are no-ops. Lets tests fuzz the override fee end to end.
/// @dev Test-only: `setFee` has no access control and no range check, so tests can also check that the PoolManager
///      rejects fees above `LPFeeLibrary.MAX_LP_FEE` (`LPFeeTooLarge`).
contract FeeOverrideV1Hook is BaseHook {
    /// @notice Fee in pips (1e6 = 100%) returned from `beforeSwap`, before the override flag is OR-ed in.
    uint24 public fee;

    /// @notice Emitted when the test changes the override fee.
    event FeeSet(uint24 fee);

    /// @param pm The PoolManager the hook is bound to.
    /// @param initialFee The override fee in pips returned until `setFee` is called.
    constructor(IPoolManager pm, uint24 initialFee) BaseHook(pm) {
        fee = initialFee;
    }

    /// @notice Sets the fee (pips) that the next swaps are charged through the override.
    function setFee(uint24 newFee) external {
        fee = newFee;
        emit FeeSet(newFee);
    }

    /// @inheritdoc BaseHook
    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeInitialize = true;
        p.afterInitialize = true;
        p.beforeAddLiquidity = true;
        p.beforeRemoveLiquidity = true;
        p.beforeSwap = true;
        p.afterSwap = true;
    }

    function _beforeInitialize(address, PoolKey calldata, uint160) internal pure override returns (bytes4) {
        return this.beforeInitialize.selector;
    }

    function _afterInitialize(address, PoolKey calldata, uint160, int24) internal pure override returns (bytes4) {
        return this.afterInitialize.selector;
    }

    function _beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4)
    {
        return this.beforeAddLiquidity.selector;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4)
    {
        return this.beforeRemoveLiquidity.selector;
    }

    /// @dev Returns the stored fee with `OVERRIDE_FEE_FLAG`; the PoolManager validates it against `MAX_LP_FEE`.
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, fee | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    function _afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        pure
        override
        returns (bytes4, int128)
    {
        return (this.afterSwap.selector, 0);
    }
}
