// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {LastMove, OracleState, WAD} from "../../src/interfaces/CuratedTypes.sol";

contract TimeWindowTriggerFuzzTest is Test {
    address internal admin = makeAddr("timelock");

    function _window(uint8 idx) internal pure returns (uint256) {
        uint256[4] memory ws = [uint256(1), 2, 5, 12];
        return ws[idx % 4];
    }

    /// @dev Independent reference of the rule (ARCHITECTURE §5, research Step 4/6); parameters read back from `t`.
    function _expected(TimeWindowTrigger t, bool zeroForOne, LastMove memory mv) internal view returns (uint256) {
        bool with_ = zeroForOne ? mv.direction == -1 : mv.direction == 1;
        if (!with_ || mv.timestamp == 0 || mv.sizeBps <= t.moveBps()) return WAD;
        uint256 age = mv.timestamp >= block.timestamp ? 0 : block.timestamp - mv.timestamp;
        return age <= t.window() ? t.kWad() : WAD;
    }

    /// @dev Split out of the fuzz test to keep the non-via-IR coverage build under the stack limit.
    function _check(TimeWindowTrigger t, bool zeroForOne, LastMove memory mv) internal view {
        OracleState memory s = OracleState({price: 3_000e18, sqrtPriceX96: 1, timestamp: block.timestamp, lastMove: mv});
        uint256 got = t.multiplier(zeroForOne, -1, 1, s);
        assertEq(got, _expected(t, zeroForOne, mv));
        assertTrue(got == WAD || got == t.kWad());
    }

    /// @dev W, k, moveBps, age, direction and side fuzzed together; directions concentrated on {-1, 0, 1}.
    function testFuzz_matchesReference(
        uint8 wIdx,
        uint256 k,
        uint256 moveBps,
        uint256 age,
        int8 dirSeed,
        uint256 sizeBps,
        bool zeroForOne,
        uint256 nowTs
    ) public {
        uint256 w = _window(wIdx);
        k = bound(k, WAD, 2e18);
        moveBps = bound(moveBps, 1, 50);
        nowTs = bound(nowTs, 1, type(uint64).max);
        vm.warp(nowTs);
        age = bound(age, 0, 3 * w); // concentrate around the window edge
        sizeBps = bound(sizeBps, 0, 2 * moveBps + 1);
        int256 direction = int256(dirSeed) % 3; // -2..2: valid, none and invalid values
        if (dirSeed == type(int8).min) direction = int256(dirSeed);

        TimeWindowTrigger t = new TimeWindowTrigger(admin, w, moveBps, k);
        _check(
            t, zeroForOne, LastMove({timestamp: age >= nowTs ? 0 : nowTs - age, direction: direction, sizeBps: sizeBps})
        );
    }

    /// @dev Age monotonicity: inside W (inclusive) and in the right direction → k; one second later → 1x.
    function testFuzz_windowEdge(uint8 wIdx, uint256 k, uint256 nowTs, bool up) public {
        uint256 w = _window(wIdx);
        k = bound(k, WAD, 2e18);
        nowTs = bound(nowTs, w + 2, type(uint64).max);
        vm.warp(nowTs);
        TimeWindowTrigger t = new TimeWindowTrigger(admin, w, 5, k);
        int256 dir = up ? int256(1) : int256(-1);
        bool zeroForOne = !up; // with the move
        for (uint256 a; a <= w; ++a) {
            assertEq(t.multiplier(zeroForOne, 0, 0, _s(nowTs - a, dir, 6)), k);
            assertEq(t.multiplier(!zeroForOne, 0, 0, _s(nowTs - a, dir, 6)), WAD); // against the move
        }
        assertEq(t.multiplier(zeroForOne, 0, 0, _s(nowTs - w - 1, dir, 6)), WAD);
    }

    /// @dev Never reverts and returns {1x, k} for any oracle payload and any block time (fail-open contract).
    function testFuzz_neverReverts_anyInput(
        bool zeroForOne,
        int256 amount,
        uint160 sqrtP,
        OracleState memory s,
        uint256 nowTs
    ) public {
        TimeWindowTrigger t = new TimeWindowTrigger(admin, 12, 5, 2e18);
        vm.warp(nowTs);
        uint256 got = t.multiplier(zeroForOne, amount, sqrtP, s);
        assertTrue(got == WAD || got == 2e18);
    }

    function testFuzz_setters_enforceBounds(uint256 w, uint256 moveBps, uint256 k) public {
        TimeWindowTrigger t = new TimeWindowTrigger(admin, 12, 5, 2e18);
        vm.startPrank(admin);

        if (w == 1 || w == 2 || w == 5 || w == 12) {
            t.setWindow(w);
            assertEq(t.window(), w);
        } else {
            vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidWindow.selector, w));
            t.setWindow(w);
        }

        if (moveBps >= t.MIN_MOVE_BPS() && moveBps <= t.MAX_MOVE_BPS()) {
            t.setMoveBps(moveBps);
            assertEq(t.moveBps(), moveBps);
        } else {
            vm.expectRevert(
                abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMoveBps.selector, moveBps)
            );
            t.setMoveBps(moveBps);
        }

        if (k >= WAD && k <= 2e18) {
            t.setMultiplier(k);
            assertEq(t.kWad(), k);
        } else {
            vm.expectRevert(abi.encodeWithSelector(TimeWindowTrigger.TimeWindowTrigger__InvalidMultiplier.selector, k));
            t.setMultiplier(k);
        }
        vm.stopPrank();
    }

    function _s(uint256 ts, int256 dir, uint256 size) internal pure returns (OracleState memory s) {
        s.price = 3_000e18;
        s.sqrtPriceX96 = 1;
        s.timestamp = ts;
        s.lastMove = LastMove({timestamp: ts, direction: dir, sizeBps: size});
    }
}
