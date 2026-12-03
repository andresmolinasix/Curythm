// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {LastMove, OracleState, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

import {FailureModes} from "./FailureModes.sol";

/// @notice Settable oracle. `update` skips signature checks (Lane A implements them); `read` honours FailureModes.
contract MockPriceOracle is IPriceOracle, FailureModes {
    OracleState internal _state;
    uint256 public quorum = 1;
    uint256 public maxChangeBps = 10_000;
    uint256 public maxFutureDrift = 1;
    uint256 public updateCount;

    // ------------------------------------------------------------------ test helpers
    function setState(OracleState calldata s) external {
        _state = s;
    }

    function setPrice(uint256 price, uint256 timestamp) external {
        _state.price = price;
        _state.timestamp = timestamp;
    }

    function setSqrtPrice(uint256 sqrtPriceX96) external {
        _state.sqrtPriceX96 = sqrtPriceX96;
    }

    function setLastMove(uint256 timestamp, int256 direction, uint256 sizeBps) external {
        _state.lastMove = LastMove({timestamp: timestamp, direction: direction, sizeBps: sizeBps});
    }

    // ------------------------------------------------------------------ IPriceOracle
    function read() external view returns (OracleState memory) {
        _applyFailure(abi.encode(_state));
        return _state;
    }

    function isStale(uint256 maxAge) external view returns (bool) {
        return _state.timestamp == 0 || block.timestamp > _state.timestamp + maxAge;
    }

    function update(PriceUpdate calldata u, bytes[] calldata signatures) external {
        _state =
            OracleState({price: u.price, sqrtPriceX96: u.sqrtPriceX96, timestamp: u.timestamp, lastMove: u.lastMove});
        ++updateCount;
        emit PriceUpdated(
            u.price,
            u.sqrtPriceX96,
            u.timestamp,
            u.lastMove.timestamp,
            u.lastMove.direction,
            u.lastMove.sizeBps,
            signatures.length
        );
    }

    function hashUpdate(PriceUpdate calldata u) external pure returns (bytes32) {
        return keccak256(abi.encode(u));
    }

    function setQuorum(uint256 newQuorum) external {
        quorum = newQuorum;
        emit QuorumSet(newQuorum);
    }

    function setMaxChangeBps(uint256 v) external {
        maxChangeBps = v;
        emit MaxChangeBpsSet(v);
    }

    function setMaxFutureDrift(uint256 v) external {
        maxFutureDrift = v;
        emit MaxFutureDriftSet(v);
    }
}
