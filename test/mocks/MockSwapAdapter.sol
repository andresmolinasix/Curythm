// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";

/// @notice Swaps at a settable rate from its own inventory (fund it first). Native ETH = address(0).
contract MockSwapAdapter is ISwapAdapter {
    using SafeERC20 for IERC20;

    /// @dev amountOut = amountIn × rateWad / 1e18 (set per direction by the test, decimals included).
    mapping(address tokenIn => mapping(address tokenOut => uint256)) public rateWad;

    function setRate(address tokenIn, address tokenOut, uint256 r) external {
        rateWad[tokenIn][tokenOut] = r;
    }

    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes calldata)
        external
        payable
        returns (uint256 amountOut)
    {
        if (tokenIn == address(0)) require(msg.value == amountIn, "MockSwapAdapter: value");
        else IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        amountOut = amountIn * rateWad[tokenIn][tokenOut] / 1e18;
        if (amountOut < minAmountOut) revert SwapAdapter__InsufficientOutput(amountOut, minAmountOut);

        if (tokenOut == address(0)) {
            (bool ok,) = msg.sender.call{value: amountOut}("");
            require(ok, "MockSwapAdapter: eth");
        } else {
            IERC20(tokenOut).safeTransfer(msg.sender, amountOut);
        }
    }

    receive() external payable {}
}
