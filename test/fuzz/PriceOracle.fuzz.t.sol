// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {PriceOracle} from "../../src/PriceOracle.sol";
import {LastMove, ORACLE_READ_RETURN_LENGTH, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

import {PriceOracleTestBase} from "../unit/PriceOracleTestBase.sol";

contract PriceOracleFuzzTest is PriceOracleTestBase {
    /// @dev Realistic-to-extreme ETH prices: 1 USDC … 1e8 USDC per ETH.
    uint256 internal constant MIN_PRICE = 1e18;
    uint256 internal constant MAX_PRICE = 1e26;

    function setUp() public {
        _deploy(5, 3);
    }

    // ------------------------------------------------------------------ sqrtPriceX96 (T24)

    /// @notice T24: the floor sqrt of a price always matches; a sqrt off by > 0.6 bp (≈ 1.2 bp in price) never does.
    function testFuzz_oracle_sqrtPriceMatchesPrice(uint256 price, bool up) public {
        price = bound(price, MIN_PRICE, MAX_PRICE);
        uint256 s = _sqrtFor(price);
        assertTrue(oracle.sqrtPriceMatches(price, s));
        // 0.4 bp in sqrt ≈ 0.8 bp in price: accepted.
        uint256 near = up ? s + s * 4 / 100_000 : s - s * 4 / 100_000;
        assertTrue(oracle.sqrtPriceMatches(price, near));
        // 0.6 bp in sqrt ≈ 1.2 bp in price: rejected, on update too.
        uint256 far = up ? s + s * 6 / 100_000 + 1 : s - s * 6 / 100_000 - 1;
        assertFalse(oracle.sqrtPriceMatches(price, far));
        PriceUpdate memory u = _upd(price, T0);
        u.sqrtPriceX96 = far;
        bytes[] memory sigs = _sign(u, 3);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__SqrtPriceMismatch.selector, price, far));
        oracle.update(u, sigs);
    }

    /// @notice sqrtPriceMatches never reverts over the whole narrow-type domain.
    function testFuzz_sqrtPriceMatches_neverReverts(uint128 price, uint160 s) public view {
        vm.assume(price > 0);
        oracle.sqrtPriceMatches(price, s);
    }

    // ------------------------------------------------------------------ change bound (T2)

    /// @notice T2: an update is accepted iff |Δ| (bps, rounded up) ≤ 150 + 5 × Δt.
    function testFuzz_oracle_cannotJumpBeyondBound(uint256 next, uint256 dt) public {
        _seed();
        dt = bound(dt, 1, 2_000);
        next = bound(next, P0 / 100, P0 * 3);
        vm.warp(T0 + dt);
        PriceUpdate memory u = _upd(next, T0 + dt);
        bytes[] memory sigs = _sign(u, 3);
        uint256 diff = next > P0 ? next - P0 : P0 - next;
        uint256 changeBps = (diff * 10_000 + P0 - 1) / P0;
        uint256 allowed = 150 + 5 * dt;
        if (changeBps > allowed) {
            vm.expectRevert(
                abi.encodeWithSelector(IPriceOracle.PriceOracle__ChangeTooLarge.selector, changeBps, allowed)
            );
            oracle.update(u, sigs);
            assertEq(oracle.read().price, P0);
        } else {
            oracle.update(u, sigs);
            assertEq(oracle.read().price, next);
        }
    }

    /// @notice Owner Q4: a back-dated walk in one block can only use timestamps in [now − 60, now + 1]. A full quorum
    ///         walking the price down by the whole allowance at every step gets at most 62 steps, and the allowance
    ///         it spends after its first accepted step is at most 61 × 150 + 5 × 61 bps (Δt sums to ≤ 61 s).
    function testFuzz_backdatedWalk_boundedByMaxUpdateAge(uint256 gap, uint256 start, uint8 stepSeed) public {
        _seed();
        gap = bound(gap, 61, 100_000);
        uint256 nowTs = T0 + gap;
        vm.warp(nowTs);
        // Start up to 10 s before the window (older timestamps are all rejected the same way).
        uint256 lo = nowTs - 70 > T0 ? nowTs - 70 : T0 + 1;
        start = bound(start, lo, nowTs);
        uint256 step = 1 + uint256(stepSeed) % 3;
        uint256 price = P0;
        uint256 accepted;
        uint256 firstTs;
        uint256 spentAfterFirst;
        uint256 prevTs = T0;
        for (uint256 ts = start; ts <= nowTs + 3; ts += step) {
            uint256 allowed = 150 + 5 * (ts - prevTs);
            if (allowed > 2_000) allowed = 2_000; // keep the walk well above zero
            uint256 next = price - price * allowed / 10_000;
            PriceUpdate memory u = _upd(next, ts);
            bytes[] memory sigs = _sign(u, 3);
            (bool ok,) = address(oracle).call(abi.encodeCall(IPriceOracle.update, (u, sigs)));
            bool inWindow = ts + 60 >= nowTs && ts <= nowTs + 1;
            assertEq(ok, inWindow, "accepted iff the timestamp is inside the window");
            if (ok) {
                if (accepted == 0) firstTs = ts;
                else spentAfterFirst += allowed;
                ++accepted;
                price = next;
                prevTs = ts;
            }
        }
        assertGe(accepted, 1);
        assertLe(accepted, 62, "more steps than the 62 timestamps in the window");
        assertGe(firstTs + 60, nowTs);
        assertLe(spentAfterFirst, 61 * 150 + 5 * 61, "walk beyond 61 s of allowance");
    }

    // ------------------------------------------------------------------ timestamps

    function testFuzz_rejectsNonIncreasingTimestamp(uint256 later, uint256 attempt) public {
        later = bound(later, T0, T0 + 1_000);
        vm.warp(later);
        _push(_upd(P0, later));
        attempt = bound(attempt, 0, later);
        PriceUpdate memory u = _upd(P0, attempt);
        bytes[] memory sigs = _sign(u, 3);
        vm.expectRevert(
            abi.encodeWithSelector(IPriceOracle.PriceOracle__NonMonotonicTimestamp.selector, later, attempt)
        );
        oracle.update(u, sigs);
    }

    function testFuzz_rejectsFuture(uint256 ahead) public {
        ahead = bound(ahead, 2, type(uint40).max - T0);
        PriceUpdate memory u = _upd(P0, T0 + ahead);
        bytes[] memory sigs = _sign(u, 3);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__TimestampInFuture.selector, T0 + ahead, T0));
        oracle.update(u, sigs);
    }

    function testFuzz_updateAgeBoundary(uint256 age) public {
        age = bound(age, 0, 200);
        vm.warp(T0 + age);
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 3);
        if (age > 60) {
            vm.expectRevert(abi.encodeWithSelector(PriceOracle.PriceOracle__UpdateTooOld.selector, T0, 60));
        }
        oracle.update(u, sigs);
    }

    // ------------------------------------------------------------------ ranges

    function testFuzz_rejectsOutOfRangeValues(uint256 price, uint256 s, uint256 mts, int256 dir, uint256 size) public {
        PriceUpdate memory u = PriceUpdate({
            price: price,
            sqrtPriceX96: s,
            timestamp: T0,
            lastMove: LastMove({timestamp: mts, direction: dir, sizeBps: size})
        });
        bool priceOk = price > 0 && price <= type(uint128).max && s > 0 && s <= type(uint160).max;
        bool moveOk = dir >= -1 && dir <= 1 && mts <= type(uint40).max && size <= type(uint16).max
            && ((mts == 0) == (dir == 0)) && ((size == 0) == (dir == 0));
        vm.assume(!(priceOk && moveOk));
        vm.expectRevert(
            priceOk
                ? IPriceOracle.PriceOracle__InvalidLastMove.selector
                : IPriceOracle.PriceOracle__InvalidPrice.selector
        );
        oracle.hashUpdate(u);
        vm.expectRevert();
        oracle.update(u, new bytes[](0));
    }

    // ------------------------------------------------------------------ signers

    /// @notice Any order other than strictly ascending is rejected; ascending with ≥ quorum valid signers passes.
    function testFuzz_signerOrder(uint256 seed, uint8 n) public {
        n = uint8(bound(n, 3, 5));
        PriceUpdate memory u = _upd(P0, T0);
        bytes32 d = oracle.hashUpdate(u);
        uint256[] memory idx = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            idx[i] = i;
        }
        // Fisher-Yates with possible duplicates: with probability, replace one index by its neighbour.
        for (uint256 i = n - 1; i > 0; --i) {
            uint256 j = uint256(keccak256(abi.encode(seed, i))) % (i + 1);
            (idx[i], idx[j]) = (idx[j], idx[i]);
        }
        if (seed % 4 == 0) idx[1] = idx[0];
        bytes[] memory sigs = new bytes[](n);
        bool ascending = true;
        bool dup;
        for (uint256 i; i < n; ++i) {
            sigs[i] = _sigOf(keys[idx[i]], d);
            if (i > 0 && addrs[idx[i]] <= addrs[idx[i - 1]]) {
                ascending = false;
                if (addrs[idx[i]] == addrs[idx[i - 1]]) dup = true;
            }
        }
        if (!ascending) vm.expectRevert();
        oracle.update(u, sigs);
        if (ascending) assertEq(oracle.read().timestamp, T0);
        if (dup) assertEq(oracle.read().timestamp, 0);
    }

    /// @notice Fewer than quorum valid signatures never update the state.
    function testFuzz_belowQuorum(uint8 n) public {
        n = uint8(bound(n, 0, 2));
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, n);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__QuorumNotMet.selector, n, 3));
        oracle.update(u, sigs);
    }

    // ------------------------------------------------------------------ read

    /// @notice read() is 192 bytes whatever was stored.
    function testFuzz_read_always192(uint256 price, int8 dirRaw, uint16 size) public {
        price = bound(price, MIN_PRICE, MAX_PRICE);
        int256 dir = int256(dirRaw) % 2; // −1, 0, 1
        LastMove memory m = dir == 0
            ? LastMove({timestamp: 0, direction: 0, sizeBps: 0})
            : LastMove({timestamp: T0, direction: dir, sizeBps: size == 0 ? 1 : size});
        _push(_upd(price, T0, m));
        (bool ok, bytes memory ret) = address(oracle).staticcall(abi.encodeCall(IPriceOracle.read, ()));
        assertTrue(ok);
        assertEq(ret.length, ORACLE_READ_RETURN_LENGTH);
    }

    function testFuzz_isStale(uint256 age, uint256 maxAge) public {
        _seed();
        age = bound(age, 0, 1e9);
        vm.warp(T0 + age);
        assertEq(oracle.isStale(maxAge), age > maxAge);
    }
}
