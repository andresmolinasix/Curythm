// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title ISwapAdapter — external venue for the StrategyManager's own swaps (ARCHITECTURE §7 method A, §9 deposits)
/// @notice The strategy never swaps in its own pool. Adapters route to other pools or an aggregator; the strategy
///         enforces `minAmountOut` itself after the call (do not trust the adapter's return value alone).
///         Native ETH is `address(0)` and is sent as msg.value.
interface ISwapAdapter {
    error SwapAdapter__InsufficientOutput(uint256 amountOut, uint256 minAmountOut);

    /// @param tokenIn address(0) for native ETH.
    /// @param data Opaque route data supplied by the keeper (private submission is an off-chain concern).
    /// @return amountOut Amount of `tokenOut` sent to msg.sender.
    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes calldata data)
        external
        payable
        returns (uint256 amountOut);
}
