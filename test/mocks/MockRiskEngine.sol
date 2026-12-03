// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Position, RiskState, RiskUpdate, SwapRecord} from "../../src/interfaces/CuratedTypes.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";

import {FailureModes} from "./FailureModes.sol";

/// @notice Records the last swap and returns a settable RiskUpdate; honours FailureModes on `recordSwap`.
contract MockRiskEngine is IRiskEngine, FailureModes {
    RiskUpdate internal _next;
    RiskState internal _state;
    SwapRecord internal _lastRecord;
    Position internal _position;
    uint256 public idleEth;
    uint256 public bandEthPer10kWad = 0.5e18;
    int256 public deltaBook;

    // ------------------------------------------------------------------ test helpers
    function setNextUpdate(RiskUpdate calldata u) external {
        _next = u;
    }

    function setDeltaBook(int256 d) external {
        deltaBook = d;
    }

    function lastRecord() external view returns (SwapRecord memory) {
        return _lastRecord;
    }

    function position() external view returns (Position memory) {
        return _position;
    }

    // ------------------------------------------------------------------ IRiskEngine
    function recordSwap(SwapRecord calldata record) external returns (RiskUpdate memory) {
        _applyFailure(abi.encode(_next));
        _lastRecord = record;
        ++_state.swapCount;
        if (record.flagged) ++_state.flaggedSwapCount;
        _state.lastUpdate = block.timestamp;
        return _next;
    }

    function setPosition(Position calldata p, uint256 idleEth_) external {
        _position = p;
        idleEth = idleEth_;
        emit PositionSet(p.tickLower, p.tickUpper, p.liquidity, idleEth_);
    }

    function setHedgePosition(int256 h) external {
        _state.hedgePosition = h;
        emit HedgePositionSet(h);
    }

    function riskState() external view returns (RiskState memory) {
        return _state;
    }

    function deltaBookAt(uint160) external view returns (int256) {
        return deltaBook;
    }

    function hedgeBand() external view returns (uint256) {
        return bandEthPer10kWad;
    }

    function setHedgeBand(uint256 b) external {
        bandEthPer10kWad = b;
        emit HedgeBandSet(b);
    }
}
