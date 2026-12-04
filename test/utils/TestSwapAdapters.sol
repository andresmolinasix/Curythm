// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Swaps at a settable rate from its own inventory and does NOT enforce min out, so the StrategyManager's own
///         balance-difference check is what reverts. `overReportWad` scales the RETURNED amount only (a lying adapter
///         that reports more than it sends); 1e18 = honest.
contract LaxSwapAdapter {
    mapping(address => mapping(address => uint256)) public rateWad;
    uint256 public overReportWad = 1e18;

    function setRate(address tokenIn, address tokenOut, uint256 r) external {
        rateWad[tokenIn][tokenOut] = r;
    }

    function setOverReport(uint256 wad) external {
        overReportWad = wad;
    }

    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256, bytes calldata)
        external
        payable
        returns (uint256)
    {
        if (tokenIn != address(0)) {
            require(IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn), "in");
        }
        uint256 amountOut = amountIn * rateWad[tokenIn][tokenOut] / 1e18;
        if (tokenOut == address(0)) {
            (bool ok,) = msg.sender.call{value: amountOut}("");
            require(ok, "eth");
        } else {
            require(IERC20(tokenOut).transfer(msg.sender, amountOut), "out");
        }
        return amountOut * overReportWad / 1e18;
    }

    receive() external payable {}
}
