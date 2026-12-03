// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title ILendingAdapter — optional rehypothecation of idle USDC (ARCHITECTURE §8). OFF in v1.
/// @notice Exists as an interface only so the StrategyManager's storage and wiring are stable. If enabled later:
///         one blue-chip USDC market, capped, and the strategy checks `availableLiquidity()` before every deposit so
///         that restoring liquidity never waits on lending utilization.
interface ILendingAdapter {
    function asset() external view returns (address);
    function balance() external view returns (uint256);
    function availableLiquidity() external view returns (uint256);
    function supply(uint256 amount) external;
    function withdraw(uint256 amount, address to) external returns (uint256 withdrawn);
}
