// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {LastMove} from "../../src/interfaces/CuratedTypes.sol";

/// @title Replay chunk rows (H2): the plain-JSON chunk format written by `python -m replay.exporter … --json-chunk N`
/// @notice One chunk = `{"events": EventRef[], "swaps": SwapRow[], "updates": UpdateRow[]}`; `events` gives the replay
///         order, each entry pointing into its kind's array. Format: `replay/exporter/writer.py`.
/// @dev `vm.parseJson` decodes object keys in **alphabetical order**, so every struct here declares its fields in that
///      order. Exception, observed on Forge 1.10.1: a nested object whose key set matches a struct of the project is
///      decoded in that struct's declared order, so `lastMove` ({direction, sizeBps, timestamp}) comes back in
///      `LastMove`'s order (timestamp, direction, sizeBps). `UpdateRow` therefore uses `LastMove` itself; the decode
///      unit test (`test_decode_handWrittenChunk`) pins this. Forge infers types from values: `sender` (0x + 40 hex) decodes as `address`, `txHash` (0x + 64 hex) as
///      `bytes32`; signed values are declared `int256` (a non-negative JSON number decodes to the same word).

/// @notice Position of one event in the replay order. `kind` 0 = oracle update, 1 = swap.
struct EventRef {
    uint256 blockNumber; // JSON "block"
    uint256 index;
    uint256 kind;
    uint256 ts;
}

/// @notice One historical v4 swap. Amounts are the swapper's deltas (positive = received by the trader), raw units
///         (token0 = ETH 18 dec, token1 = USDC 6 dec); `sqrtPriceX96`, `liquidity` and `tick` are the pool state after it.
struct SwapRow {
    int256 amount0;
    int256 amount1;
    uint256 blockNumber; // JSON "block"
    uint256 fee;
    uint256 liquidity;
    uint256 logIndex;
    address sender;
    uint256 sqrtPriceX96;
    int256 tick;
    uint256 ts;
    bytes32 txHash;
}

/// @notice One oracle push decided by G1's policy (unsigned; the harness signs it). `timestamp` is the signed
///         observation second; `ts` the block timestamp it executes at.
struct UpdateRow {
    uint256 blockNumber; // JSON "block"
    LastMove lastMove;
    uint256 price;
    string reason;
    uint256 sqrtPriceX96;
    uint256 timestamp;
    uint256 ts;
}
