// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {HedgeIntent} from "./CuratedTypes.sol";

/// @title ICuratedEvents — events emitted by more than one contract
/// @notice The hedge keeper (G3) consumes `HedgeIntentRaised` from both the hook (afterSwap, ARCHITECTURE §4) and the
///         StrategyManager (right after a re-centre or pull/restore, §7), with one ABI.
interface ICuratedEvents {
    event HedgeIntentRaised(HedgeIntent intent);
}
