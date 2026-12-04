// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Position, RangeConfig} from "../interfaces/CuratedTypes.sol";
import {ISwapAdapter} from "../interfaces/ISwapAdapter.sol";

/// @title StrategyState — the StrategyManager's mutable state, in one struct
/// @notice StrategyManager keeps one `StrategyState` in storage. Its feature libraries (E2 `RecentreLib`, E4, E6; see
///         design/changes/E2-size.md, option A) take it as `StrategyState storage` from public functions, so they
///         run by DELEGATECALL in the StrategyManager's context against a layout the compiler checks. New fields go at
///         the end (append-only), so the order of existing fields never changes.
struct StrategyState {
    /// @dev The bound vault (one-shot `bindVault`); address(0) until bound.
    address vault;
    /// @dev The single active range; liquidity 0 = none.
    Position position;
    /// @dev The RangePolicy config (timelock, bounds in code).
    RangeConfig rangeConfig;
    /// @dev Idle native ETH, internal accounting (direct transfers are not counted).
    uint256 idleEth;
    /// @dev Idle USDC (1e6), internal accounting, including the withdrawal buffer.
    uint256 idleUsdc;
    // ---- E2 (RangePolicy)
    /// @dev External venue for Method A's imbalance swap (timelock `setSwapAdapter`).
    ISwapAdapter swapAdapter;
    /// @dev Edge-dwell timer start (`pokeEdge`); 0 = not running.
    uint64 edgeSince;
    /// @dev Minimum seconds between re-centres (timelock, [60 s, 1 h]).
    uint32 minRecentreInterval;
    /// @dev Timestamp of the last re-centre; 0 = none yet.
    uint64 lastRecentre;
}
