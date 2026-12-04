// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";

import {StrategyManager} from "../../src/StrategyManager.sol";
import {NavBreakdown, Position, RangeConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {RecentreLib} from "../../src/libraries/RecentreLib.sol";

/// @title StrategyManagerHarness — exposes E1's internal add/remove path and NAV math to tests
/// @notice Test-only: no access control on the `exposed_*` functions. In production the add/remove primitives are
///         reached only through the keeper functions of E2/E4/E7.
contract StrategyManagerHarness is StrategyManager {
    constructor(IPoolManager poolManager_, ICuratedHook hook_, IERC20 usdc_, address admin, RangeConfig memory config)
        StrategyManager(poolManager_, hook_, usdc_, admin, config)
    {}

    function exposed_addLiquidity(int24 tickLower, int24 tickUpper, uint128 liquidity) external returns (BalanceDelta) {
        return _addLiquidity(tickLower, tickUpper, liquidity);
    }

    function exposed_removeLiquidity(uint128 liquidity) external returns (BalanceDelta) {
        return _removeLiquidity(liquidity);
    }

    /// @notice Credit native ETH to idle (E1 has no ETH entry; E7 buys it with an external swap).
    function exposed_fundEth() external payable {
        _s.idleEth += msg.value;
    }

    function exposed_navAt(uint256 price, uint160 sqrtPriceX96) external view returns (NavBreakdown memory) {
        return _navAt(price, sqrtPriceX96);
    }

    function exposed_deviationBps(uint160 sqrtPool, uint256 sqrtOracle) external pure returns (uint256) {
        return _deviationBps(sqrtPool, sqrtOracle);
    }

    /// @notice The re-centre add into the empty pool (E2), with this call's checked oracle state.
    function exposed_addLiquidityRepriced(int24 tickLower, int24 tickUpper, uint128 liquidity)
        external
        returns (BalanceDelta)
    {
        return _addLiquidityRepriced(tickLower, tickUpper, liquidity, _checkedOracle());
    }

    /// @notice `RecentreLib.rebalance` on this strategy's state (E2), at the checked oracle price.
    function exposed_rebalance(int24 tickLower, int24 tickUpper, uint256 eth, uint256 usdcAmt)
        external
        returns (uint256, uint256, uint256, uint256)
    {
        return RecentreLib.rebalance(_s, usdc, _checkedOracle(), tickLower, tickUpper, eth, usdcAmt, 0, "");
    }

    /// @notice Overwrite the position and idle balances (NAV fuzzing without a pool).
    function exposed_setState(Position calldata p, uint256 idleEth_, uint256 idleUsdc_) external {
        _s.position = p;
        _s.idleEth = idleEth_;
        _s.idleUsdc = idleUsdc_;
    }
}
