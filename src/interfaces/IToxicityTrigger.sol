// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {OracleState} from "./CuratedTypes.sol";

/// @title IToxicityTrigger — pluggable fee multiplier for a swap (ARCHITECTURE §5)
/// @notice Implementations: TimeWindowTrigger (default; W = 12 s, moveBps = 5, k = 2.0), GapTrigger,
///         CounterMoveDiscount (off), CompositeTrigger (later). Swappable by governance without redeploying the pool.
///         Direction (token0 = ETH): after an up-move ETH buys (`zeroForOne == false`) are surcharged; after a
///         down-move ETH sells (`zeroForOne == true`) are surcharged. Sender-blind.
/// @dev FAIL-OPEN CONTRACT: the hook calls `multiplier` via a gas-capped `staticcall` and accepts the result only if
///      the return data is exactly `TRIGGER_RETURN_LENGTH` (32) bytes. Implementations must be view, make no external
///      calls (all inputs are passed in), and have bounded gas. The hook clamps the result to
///      [0, HookConfig.maxMultiplierWad] and the resulting fee to [minFee, maxFee].
interface IToxicityTrigger {
    /// @param zeroForOne Swap direction (true = selling ETH for USDC).
    /// @param amountSpecified v4 convention: negative = exact input, positive = exact output.
    /// @param sqrtPriceX96 Pool price before the swap.
    /// @param oracle Oracle state already read (and freshness-checked) by the hook.
    /// @return multiplierWad Fee multiplier, 1e18 = base fee. > 1e18 means the swap is flagged (surcharged).
    function multiplier(bool zeroForOne, int256 amountSpecified, uint160 sqrtPriceX96, OracleState calldata oracle)
        external
        view
        returns (uint256 multiplierWad);
}
