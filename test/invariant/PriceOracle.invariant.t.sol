// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {PriceOracle} from "../../src/PriceOracle.sol";
import {LastMove, ORACLE_READ_RETURN_LENGTH, OracleState, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

import {PriceOracleTestBase} from "../unit/PriceOracleTestBase.sol";

/// @dev Posts random signed updates (valid and invalid: back-dated, future, too old, over the bound, rewritten
///      lastMove, below quorum) and moves time. Records the last observed state as ghosts.
contract PriceOracleHandler is PriceOracleTestBase {
    uint256 public ghostMaxTimestamp;
    uint256 public ghostMaxMoveTimestamp;
    uint256 public accepted;
    uint256 public calls;

    constructor(PriceOracle o, uint256[] memory k, address[] memory a) {
        oracle = o;
        keys = k;
        addrs = a;
    }

    function warp(uint256 dt) external {
        dt = bound(dt, 0, 600);
        vm.warp(block.timestamp + dt);
    }

    function post(uint256 tsSeed, uint256 priceSeed, uint256 moveSeed, uint8 nSigs) external {
        ++calls;
        OracleState memory s = oracle.read();
        // Timestamp anywhere from 70 s back to 3 s ahead (some invalid).
        uint256 ts = block.timestamp + 3 - bound(tsSeed, 0, 73);
        // Price within ±4% of the stored one (or P0 before the first update); some over the bound.
        uint256 base = s.price == 0 ? P0 : s.price;
        uint256 price = bound(priceSeed, base * 96 / 100, base * 104 / 100);
        LastMove memory m;
        uint256 mode = moveSeed % 4;
        if (mode == 0) {
            m = s.lastMove; // carried
        } else if (mode == 1) {
            uint256 mts = bound(moveSeed >> 8, s.lastMove.timestamp, ts);
            if (mts == 0) mts = ts;
            m = LastMove({timestamp: mts, direction: (moveSeed >> 4) % 2 == 0 ? int256(1) : int256(-1), sizeBps: 6});
        } else if (mode == 2) {
            m = LastMove({timestamp: s.lastMove.timestamp, direction: s.lastMove.direction, sizeBps: 99}); // rewrite
        } else {
            m = LastMove({timestamp: 0, direction: 0, sizeBps: 0});
        }
        PriceUpdate memory u = _upd(price, ts, m);
        (bool hashable,) = address(oracle).staticcall(abi.encodeCall(IPriceOracle.hashUpdate, (u)));
        if (!hashable) return;
        bytes[] memory sigs = _sign(u, bound(nSigs, 1, 5));
        (bool ok,) = address(oracle).call(abi.encodeCall(IPriceOracle.update, (u, sigs)));
        if (ok) ++accepted;
        OracleState memory after_ = oracle.read();
        if (after_.timestamp > ghostMaxTimestamp) ghostMaxTimestamp = after_.timestamp;
        if (after_.lastMove.timestamp > ghostMaxMoveTimestamp) ghostMaxMoveTimestamp = after_.lastMove.timestamp;
    }
}

contract PriceOracleInvariantTest is PriceOracleTestBase {
    PriceOracleHandler internal handler;

    function setUp() public {
        _deploy(5, 3);
        _seed();
        handler = new PriceOracleHandler(oracle, keys, addrs);
        targetContract(address(handler));
        bytes4[] memory sel = new bytes4[](2);
        sel[0] = PriceOracleHandler.warp.selector;
        sel[1] = PriceOracleHandler.post.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: sel}));
    }

    /// @notice The stored timestamp never decreases: it always equals the maximum ever observed.
    function invariant_timestampMonotone() public view {
        uint256 ts = oracle.read().timestamp;
        assertGe(ts, T0);
        assertEq(ts, _max(handler.ghostMaxTimestamp(), T0));
    }

    /// @notice lastMove.timestamp never decreases and is never after the price timestamp.
    function invariant_lastMoveMonotone() public view {
        OracleState memory s = oracle.read();
        assertEq(s.lastMove.timestamp, handler.ghostMaxMoveTimestamp());
        assertLe(s.lastMove.timestamp, s.timestamp);
        assertTrue(s.lastMove.direction >= -1 && s.lastMove.direction <= 1);
        assertEq(s.lastMove.timestamp == 0, s.lastMove.direction == 0);
    }

    /// @notice read() always succeeds with exactly 192 bytes; the stored sqrtPriceX96 matches the stored price.
    function invariant_readShapeAndSqrt() public view {
        (bool ok, bytes memory ret) = address(oracle).staticcall(abi.encodeCall(IPriceOracle.read, ()));
        assertTrue(ok);
        assertEq(ret.length, ORACLE_READ_RETURN_LENGTH);
        OracleState memory s = abi.decode(ret, (OracleState));
        assertTrue(oracle.sqrtPriceMatches(s.price, s.sqrtPriceX96));
    }

    /// @notice The handler must exercise the accepting path, or the invariants prove nothing.
    function afterInvariant() public {
        emit log_named_uint("post calls", handler.calls());
        emit log_named_uint("accepted updates", handler.accepted());
        assertGt(handler.accepted(), 0, "no update was ever accepted");
    }

    function _max(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a : b;
    }
}
