// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";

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

/// @notice A malicious swap adapter: swaps honestly at a settable rate, but first makes one configured call
///         (`target.call(data)`), e.g. into the vault's deposit/withdraw or back into `recentre`, and bubbles its revert.
contract ReentrantSwapAdapter {
    mapping(address => mapping(address => uint256)) public rateWad;
    address public target;
    bytes public data;

    function setRate(address tokenIn, address tokenOut, uint256 r) external {
        rateWad[tokenIn][tokenOut] = r;
    }

    function setReentry(address target_, bytes calldata data_) external {
        target = target_;
        data = data_;
    }

    function approveToken(address token, address spender) external {
        require(IERC20(token).approve(spender, type(uint256).max), "approve");
    }

    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256, bytes calldata)
        external
        payable
        returns (uint256 amountOut)
    {
        if (tokenIn != address(0)) {
            require(IERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn), "in");
        }
        if (target != address(0)) Address.functionCall(target, data); // bubbles the revert
        amountOut = amountIn * rateWad[tokenIn][tokenOut] / 1e18;
        if (tokenOut == address(0)) {
            (bool ok,) = msg.sender.call{value: amountOut}("");
            require(ok, "eth");
        } else {
            require(IERC20(tokenOut).transfer(msg.sender, amountOut), "out");
        }
    }

    receive() external payable {}
}

/// @notice Stand-in vault (etched over the fixture's VaultStub): `deposit` pulls USDC from the caller into the strategy
///         and calls `onDeposit`; `withdraw` calls `payWithdrawal` to the caller.
contract ReentrantVaultStub {
    address public immutable strategy;
    IERC20 public immutable usdc;

    constructor(address strategy_, IERC20 usdc_) {
        strategy = strategy_;
        usdc = usdc_;
    }

    function deposit(uint256 assets) external {
        require(usdc.transferFrom(msg.sender, strategy, assets), "pull");
        Address.functionCall(strategy, abi.encodeWithSignature("onDeposit(uint256)", assets));
    }

    function withdraw(uint256 assets) external {
        Address.functionCall(strategy, abi.encodeWithSignature("payWithdrawal(address,uint256)", msg.sender, assets));
    }
}
