// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {HedgeReport} from "../../src/interfaces/CuratedTypes.sol";
import {IHedgeReporter} from "../../src/interfaces/IHedgeReporter.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";

/// @notice Accepts reports without signature/bounds checks (Lane E6 implements them); enforces nonce order and
///         staleness so NAV-guard paths can be exercised. Optionally forwards the position to a RiskEngine.
contract MockHedgeReporter is IHedgeReporter {
    HedgeReport internal _latest;
    IRiskEngine public riskEngine;
    uint256 public maxEquityChangeBps = 10_000;
    uint256 public maxPositionChange = type(uint256).max;
    uint256 public maxReportAge = 1 hours;

    function setRiskEngine(IRiskEngine r) external {
        riskEngine = r;
    }

    function report(HedgeReport calldata r, bytes calldata) external {
        if (r.nonce <= _latest.nonce) revert HedgeReporter__StaleNonce(_latest.nonce, r.nonce);
        _latest = r;
        if (address(riskEngine) != address(0)) riskEngine.setHedgePosition(r.position);
        emit HedgeReported(
            r.position,
            r.equityUsdc,
            r.marginBalanceUsdc,
            r.fundingPaidUsdc,
            r.cumulativeDepositsUsdc,
            r.cumulativeWithdrawalsUsdc,
            r.timestamp,
            r.nonce
        );
    }

    function hashReport(HedgeReport calldata r) external pure returns (bytes32) {
        return keccak256(abi.encode(r));
    }

    function latest() external view returns (HedgeReport memory) {
        return _latest;
    }

    function hedgePosition() external view returns (int256) {
        return _latest.position;
    }

    function isStale() public view returns (bool) {
        return _latest.timestamp == 0 || block.timestamp > _latest.timestamp + maxReportAge;
    }

    function hedgeEquity() external view returns (int256) {
        if (isStale()) revert HedgeReporter__NonMonotonicTimestamp(_latest.timestamp, block.timestamp);
        return _latest.equityUsdc;
    }

    function setBounds(uint256 a, uint256 b, uint256 c) external {
        (maxEquityChangeBps, maxPositionChange, maxReportAge) = (a, b, c);
        emit BoundsSet(a, b, c);
    }
}
