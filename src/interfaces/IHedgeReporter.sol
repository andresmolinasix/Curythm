// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {HedgeReport} from "./CuratedTypes.sol";

/// @title IHedgeReporter — on-chain record of the off-chain perp hedge (ARCHITECTURE §10)
/// @notice v1 trust disclosure: the Hyperliquid account is operated off-chain by the hedge keeper. Reports are
///         EIP-712 signed by a HEDGE_REPORTER_ROLE key and bounded: nonce strictly increasing, timestamp monotonic and
///         not in the future, |Δequity| and |Δposition| per report within bounds. Equity enters vault NAV; the
///         position is pushed to the RiskEngine for Δ_book − hedge. There is no on-chain Reserve in v1: margin is
///         vault capital on the venue, reported as `marginBalanceUsdc` and counted in `equityUsdc`. The cumulative
///         deposit/withdrawal counters must never decrease; the strategy compares them with its own `marginSent` /
///         `marginReturned` to value USDC in transit.
interface IHedgeReporter {
    event HedgeReported(
        int256 position,
        int256 equityUsdc,
        uint256 marginBalanceUsdc,
        uint256 fundingPaidUsdc,
        uint256 cumulativeDepositsUsdc,
        uint256 cumulativeWithdrawalsUsdc,
        uint256 timestamp,
        uint256 nonce
    );
    event BoundsSet(uint256 maxEquityChangeBps, uint256 maxPositionChange, uint256 maxReportAge);

    error HedgeReporter__InvalidSignature();
    error HedgeReporter__StaleNonce(uint256 latest, uint256 attempted);
    error HedgeReporter__NonMonotonicTimestamp(uint256 latest, uint256 attempted);
    error HedgeReporter__TimestampInFuture(uint256 timestamp);
    error HedgeReporter__EquityChangeOutOfBounds(int256 previous, int256 attempted);
    error HedgeReporter__PositionChangeOutOfBounds(int256 previous, int256 attempted);
    error HedgeReporter__ParameterOutOfBounds();
    error HedgeReporter__CumulativeDecreased();

    /// @notice Submit a signed report (permissionless relay of a signed payload).
    function report(HedgeReport calldata r, bytes calldata signature) external;

    function hashReport(HedgeReport calldata r) external view returns (bytes32);

    function latest() external view returns (HedgeReport memory);
    function hedgePosition() external view returns (int256);

    /// @notice Equity used by NAV. Reverts if the latest report is older than `maxReportAge` (NAV must not price
    ///         with a stale hedge; deposits/withdrawals are then rejected through the NAV guard).
    function hedgeEquity() external view returns (int256);

    function isStale() external view returns (bool);

    function maxEquityChangeBps() external view returns (uint256);
    function maxPositionChange() external view returns (uint256); // ETH, 1e18
    function maxReportAge() external view returns (uint256); // seconds
    function setBounds(uint256 maxEquityChangeBps_, uint256 maxPositionChange_, uint256 maxReportAge_) external; // timelock
}
