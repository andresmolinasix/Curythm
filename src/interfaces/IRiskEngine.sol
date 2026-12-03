// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Position, RiskState, RiskUpdate, SwapRecord} from "./CuratedTypes.sol";

/// @title IRiskEngine — cheap on-chain accumulators updated after every swap (ARCHITECTURE §2, §4)
/// @notice Holds cumulative flagged/unflagged volume and fees, oracle-age counters, Δ_book and the latest hedge
///         position. σ_1h, σ_fee,24h and r are NOT computed here: the off-chain monitor (G4) derives them by diffing
///         these counters and pool state (ARCHITECTURE v1.3 §8).
/// @dev FAIL-OPEN CONTRACT: the hook calls `recordSwap` with a gas cap (`HookConfig.riskGas`) via a low-level call
///      and accepts the result only if the return data is exactly `RISK_RECORD_RETURN_LENGTH` (192) bytes. A failure
///      skips accounting for that swap (counted off-chain from the hook's Alert) and never reverts the swap.
///      Δ_book is computed from the pushed position and idle ETH at `sqrtPriceX96After` — a handful of positions, no
///      tick walk, no external calls.
interface IRiskEngine {
    // ------------------------------------------------------------------ events
    event PositionSet(int24 tickLower, int24 tickUpper, uint128 liquidity, uint256 idleEth);
    event HedgePositionSet(int256 hedgePosition);
    event HedgeBandSet(uint256 bandEthPer10kWad);

    // ------------------------------------------------------------------ errors
    error RiskEngine__NotHook(address caller);
    error RiskEngine__NotStrategyManager(address caller);
    error RiskEngine__NotHedgeReporter(address caller);
    error RiskEngine__ParameterOutOfBounds();

    // ------------------------------------------------------------------ hook path

    /// @notice Record one swap. Only the hook.
    /// @return update Δ_book, hedge, band, active range and RISK_FLAG_* bits (hedge needed, left range).
    function recordSwap(SwapRecord calldata record) external returns (RiskUpdate memory update);

    // ------------------------------------------------------------------ state pushes

    /// @notice Strategy pushes its single active position and idle ETH whenever they change. Only the StrategyManager.
    function setPosition(Position calldata position, uint256 idleEth) external;

    /// @notice Latest perp position from the hedge reporter. Only the IHedgeReporter.
    function setHedgePosition(int256 hedgePosition) external;

    // ------------------------------------------------------------------ views
    function riskState() external view returns (RiskState memory);

    /// @notice Δ_book (ETH, 1e18) at a given price: LP position Δ + idle ETH.
    function deltaBookAt(uint160 sqrtPriceX96) external view returns (int256);

    /// @notice Current band (ETH, 1e18) scaled to capital: bandEthPer10k × capital / 10,000 USDC.
    function hedgeBand() external view returns (uint256);

    // ------------------------------------------------------------------ parameters (timelock)
    /// @notice Hedge band per $10K of capital, ETH 1e18 (default 0.5e18; allowed 0.5e18–1.0e18, ARCHITECTURE §12).
    function bandEthPer10kWad() external view returns (uint256);
    function setHedgeBand(uint256 bandEthPer10kWad_) external;
}
