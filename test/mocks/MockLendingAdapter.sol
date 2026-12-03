// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {ILendingAdapter} from "../../src/interfaces/ILendingAdapter.sol";

/// @notice Holds supplied USDC 1:1; `availableLiquidity` can be capped to simulate high utilization. Off in v1.
contract MockLendingAdapter is ILendingAdapter {
    using SafeERC20 for IERC20;

    address public immutable asset;
    uint256 public balance;
    uint256 public liquidityCap = type(uint256).max;

    constructor(address asset_) {
        asset = asset_;
    }

    function setLiquidityCap(uint256 c) external {
        liquidityCap = c;
    }

    function availableLiquidity() public view returns (uint256) {
        return balance < liquidityCap ? balance : liquidityCap;
    }

    function supply(uint256 amount) external {
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        balance += amount;
    }

    function withdraw(uint256 amount, address to) external returns (uint256 withdrawn) {
        uint256 avail = availableLiquidity();
        withdrawn = amount < avail ? amount : avail;
        balance -= withdrawn;
        IERC20(asset).safeTransfer(to, withdrawn);
    }
}
