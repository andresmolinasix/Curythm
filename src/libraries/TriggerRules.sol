// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LastMove} from "../interfaces/CuratedTypes.sol";

/// @title TriggerRules — the toxicity rules as pure functions (B3; used by CounterMoveDiscount and CompositeTrigger)
/// @notice Same definitions as TimeWindowTrigger (B1) and GapTrigger (B2); B1/B2 keep their own code (accepted) and
///         fuzz tests prove the new contracts equal them rule by rule. Every function is total: no input reverts, and
///         an input a rule cannot evaluate makes that rule not fire.
/// @dev token0 = ETH. An up-move (+1) is with ETH buys (`zeroForOne == false`) and against ETH sells; a down-move (-1)
///      is with ETH sells (`zeroForOne == true`) and against ETH buys.
library TriggerRules {
    uint256 internal constant Q96 = 1 << 96;
    uint256 internal constant PIPS = 1e6;
    /// @notice Oracle prices above this are invalid for the gap rule (keeps its maths in int256), as in GapTrigger.
    uint256 internal constant MAX_PRICE = type(uint128).max;

    /// @notice Direction of a qualifying last move, or 0 if there is none: direction exactly ±1, timestamp ≠ 0,
    ///         `sizeBps > moveBps` (strict) and age ≤ `window` (inclusive; a future timestamp counts as age 0).
    function qualifyingMove(LastMove calldata mv, uint256 nowTs, uint256 window, uint256 moveBps)
        internal
        pure
        returns (int256 direction)
    {
        direction = mv.direction;
        if ((direction != 1 && direction != -1) || mv.timestamp == 0 || mv.sizeBps <= moveBps) return 0;
        if (mv.timestamp < nowTs && nowTs - mv.timestamp > window) return 0;
    }

    /// @notice True if the swap trades in the move's direction (`direction` ∈ {+1, −1}; 0 → false).
    function withMove(bool zeroForOne, int256 direction) internal pure returns (bool) {
        return zeroForOne ? direction == -1 : direction == 1;
    }

    /// @notice True if the swap trades against the move's direction (`direction` ∈ {+1, −1}; 0 → false).
    function againstMove(bool zeroForOne, int256 direction) internal pure returns (bool) {
        return zeroForOne ? direction == 1 : direction == -1;
    }

    /// @notice Pool price in USDC per ETH, 1e18: ⌊⌊s² / 2^96⌋ · 1e30 / 2^96⌋ (same as GapTrigger.poolPrice).
    function poolPrice(uint160 sqrtPriceX96) internal pure returns (uint256) {
        return Math.mulDiv(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q96), 1e30, Q96);
    }

    /// @notice Gap rule (research Step 4): x = d − fee > δ, with d = −sign(q)·(P_pool − P_ref)/P_ref, compared exactly
    ///         as diff · 1e6 > (fee + δ) · P_ref. False for sqrtPriceX96 == 0, price == 0 or price > MAX_PRICE.
    /// @dev No overflow for any input once price ≤ MAX_PRICE and |fee + δ| < 2^20 (see GapTrigger).
    function gapExceeds(bool zeroForOne, uint160 sqrtPriceX96, uint256 price, uint256 feePips, int256 deltaPips)
        internal
        pure
        returns (bool)
    {
        if (sqrtPriceX96 == 0 || price == 0 || price > MAX_PRICE) return false;
        // casts are safe: poolPrice < 2^229, price ≤ 2^128, feePips ≤ 1e6.
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 pool = int256(poolPrice(sqrtPriceX96));
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 r = int256(price);
        int256 diff = zeroForOne ? pool - r : r - pool;
        // forge-lint: disable-next-line(unsafe-typecast)
        return diff * int256(PIPS) > (int256(feePips) + deltaPips) * r;
    }
}
