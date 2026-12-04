// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";

/// @title DemoSwapAdapter — DEMO ONLY: the simulated external swap venue for the testnet demo
/// @notice Fills ETH⇄USDC at the oracle price minus a fixed cost (`costBps`), from its own inventory, so it follows
///         every signed price push without anyone setting rates. The admin can take the remaining testnet ETH and
///         tokens back with `withdraw`. Native ETH = address(0); USDC has 6 decimals; the oracle price is USDC per ETH
///         × 1e18. Never for production.
contract DemoSwapAdapter is ISwapAdapter {
    using SafeERC20 for IERC20;

    address public immutable admin;
    IPriceOracle public immutable oracle;
    address public immutable usdc;
    uint256 public immutable costBps;

    error DemoSwapAdapter__NotAdmin();
    error DemoSwapAdapter__UnsupportedPair();
    error DemoSwapAdapter__NoPrice();

    constructor(address admin_, IPriceOracle oracle_, address usdc_, uint256 costBps_) {
        require(costBps_ < 10_000, "DemoSwapAdapter: cost");
        admin = admin_;
        oracle = oracle_;
        usdc = usdc_;
        costBps = costBps_;
    }

    /// @notice Output for `amountIn` at the current oracle price minus `costBps`.
    function quote(address tokenIn, address tokenOut, uint256 amountIn) public view returns (uint256) {
        uint256 price = oracle.read().price;
        if (price == 0) revert DemoSwapAdapter__NoPrice();
        uint256 keep = 10_000 - costBps;
        if (tokenIn == address(0) && tokenOut == usdc) {
            // wei → USDC (6 dec): amount × price / 1e30
            return Math.mulDiv(amountIn, price * keep, 1e30 * 10_000);
        }
        if (tokenIn == usdc && tokenOut == address(0)) {
            // USDC (6 dec) → wei: amount × 1e30 / price
            return Math.mulDiv(amountIn, 1e30 * keep, price * 10_000);
        }
        revert DemoSwapAdapter__UnsupportedPair();
    }

    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes calldata)
        external
        payable
        returns (uint256 amountOut)
    {
        amountOut = quote(tokenIn, tokenOut, amountIn);
        if (amountOut < minAmountOut) revert SwapAdapter__InsufficientOutput(amountOut, minAmountOut);

        if (tokenIn == address(0)) require(msg.value == amountIn, "DemoSwapAdapter: value");
        else IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        if (tokenOut == address(0)) {
            (bool ok,) = msg.sender.call{value: amountOut}("");
            require(ok, "DemoSwapAdapter: eth");
        } else {
            IERC20(tokenOut).safeTransfer(msg.sender, amountOut);
        }
    }

    /// @notice Returns inventory to `to` (native ETH when `token` is address(0)). Admin only.
    function withdraw(address token, address to, uint256 amount) external {
        if (msg.sender != admin) revert DemoSwapAdapter__NotAdmin();
        if (token == address(0)) {
            (bool ok,) = to.call{value: amount}("");
            require(ok, "DemoSwapAdapter: eth");
        } else {
            IERC20(token).safeTransfer(to, amount);
        }
    }

    receive() external payable {}
}
