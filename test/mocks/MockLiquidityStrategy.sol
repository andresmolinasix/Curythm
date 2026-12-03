// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title MockLiquidityStrategy — a StrategyManager stand-in that really adds and removes liquidity
/// @notice Calls the PoolManager itself inside its own `unlockCallback`, the way the real StrategyManager does
///         (ARCHITECTURE §3/§4), so the hook's liquidity gate sees `sender == this`. Holds native ETH and USDC and
///         settles / takes both currencies itself. Register it as the hook's StrategyManager in tests (D2, E1, I1)
///         until the real one exists.
/// @dev Test-only: `modifyLiquidity` has no access control. Only the hook's address check matters, so this is not a
///      full IStrategyManager.
contract MockLiquidityStrategy is IUnlockCallback {
    IPoolManager public immutable manager;

    error MockLiquidityStrategy__NotPoolManager(address caller);

    constructor(IPoolManager manager_) {
        manager = manager_;
    }

    /// @notice Accepts native ETH (funding, and ETH taken from the pool).
    receive() external payable {}

    /// @notice Adds (liquidityDelta > 0) or removes (< 0) liquidity on `key` with this contract as the owner.
    /// @return delta The caller delta (principal plus accrued fees) from the PoolManager.
    function modifyLiquidity(PoolKey calldata key, ModifyLiquidityParams calldata params)
        external
        returns (BalanceDelta delta)
    {
        delta = abi.decode(manager.unlock(abi.encode(key, params)), (BalanceDelta));
    }

    /// @inheritdoc IUnlockCallback
    /// @dev Only the PoolManager. Settles negative deltas from this contract's balance, takes positive ones to it.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(manager)) revert MockLiquidityStrategy__NotPoolManager(msg.sender);
        (PoolKey memory key, ModifyLiquidityParams memory params) = abi.decode(data, (PoolKey, ModifyLiquidityParams));
        (BalanceDelta delta,) = manager.modifyLiquidity(key, params, "");
        _resolve(key.currency0, delta.amount0());
        _resolve(key.currency1, delta.amount1());
        return abi.encode(delta);
    }

    function _resolve(Currency currency, int128 amount) internal {
        if (amount < 0) {
            uint256 owed = uint256(int256(-amount));
            if (currency.isAddressZero()) {
                manager.settle{value: owed}();
            } else {
                manager.sync(currency);
                require(IERC20(Currency.unwrap(currency)).transfer(address(manager), owed), "transfer failed");
                manager.settle();
            }
        } else if (amount > 0) {
            manager.take(currency, address(this), uint256(int256(amount)));
        }
    }
}
