// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {GapTrigger} from "../../src/GapTrigger.sol";
import {LastMove, OracleState, WAD} from "../../src/interfaces/CuratedTypes.sol";

contract GapTriggerFuzzTest is Test {
    address internal admin = makeAddr("timelock");

    function _o(uint256 price) internal pure returns (OracleState memory o) {
        o.price = price;
        o.lastMove = LastMove(0, 0, 0);
    }

    function _deploy(uint256 fee, int256 delta, uint256 k) internal returns (GapTrigger) {
        return new GapTrigger(admin, bound(fee, 1, 1_000_000), bound(delta, -1_000, 2_000), bound(k, WAD, 2e18));
    }

    /// @dev Never reverts and returns {1x, k} for any input (fail-open contract).
    function testFuzz_neverReverts_anyInput(
        uint256 fee,
        int256 delta,
        uint256 k,
        bool zeroForOne,
        int256 amount,
        uint160 sqrtP,
        OracleState memory o
    ) public {
        GapTrigger t = _deploy(fee, delta, k);
        uint256 got = t.multiplier(zeroForOne, amount, sqrtP, o);
        assertTrue(got == WAD || got == t.kWad());
    }

    /// @dev Matches the rule written independently: d in 1e-18 units with signed division, compared with
    ///      (fee + δ)·1e12. Realistic prices (1 … 1e6 USDC/ETH); near-ties (|d·1e6 − T·1e18| ≤ 1e6 wei of WAD) skipped,
    ///      where flooring d can differ from the contract's exact comparison.
    function testFuzz_matchesReference(uint256 fee, int256 delta, bool zeroForOne, uint256 sqrtSeed, uint256 price)
        public
    {
        GapTrigger t = _deploy(fee, delta, 2e18);
        price = bound(price, 1e18, 1e24);
        // sqrtPriceX96 for pool prices ≈ 1 … 1e6 USDC/ETH: raw price 1e-12 … 1e-6 → sqrt ≈ 2^96·1e-6 … 2^96·1e-3
        uint160 s = uint160(bound(sqrtSeed, uint256(1 << 96) / 1e6, uint256(1 << 96) / 1e3));
        int256 pool = int256(t.poolPrice(s));
        int256 r = int256(price);
        int256 dWad = (zeroForOne ? pool - r : r - pool) * 1e18 / r; // 1e18 = 100 %
        int256 tWad = (int256(t.baseFeePips()) + t.deltaPips()) * 1e12; // pips → WAD
        int256 gap = dWad - tWad;
        vm.assume(gap > 1 || gap < -1);
        bool want = dWad > tWad;
        assertEq(t.multiplier(zeroForOne, 0, s, _o(price)) != WAD, want);
    }

    /// @dev Monotone: a buy only gets more flagged as P_ref rises; a sell only as the pool price rises; a larger δ never
    ///      adds a flag.
    function testFuzz_monotone(uint256 fee, int256 delta, uint160 s, uint256 p1, uint256 p2, int256 d2) public {
        GapTrigger t = _deploy(fee, delta, 2e18);
        vm.assume(s > 0);
        p1 = bound(p1, 1, type(uint128).max);
        p2 = bound(p2, p1, type(uint128).max);
        // buy: ref p1 → p2 (higher) can only turn the flag on
        if (t.multiplier(false, 0, s, _o(p1)) != WAD) assertTrue(t.multiplier(false, 0, s, _o(p2)) != WAD);
        // sell: higher ref can only turn the flag off
        if (t.multiplier(true, 0, s, _o(p2)) != WAD) assertTrue(t.multiplier(true, 0, s, _o(p1)) != WAD);
        // δ up: never adds a flag
        bool before = t.multiplier(false, 0, s, _o(p1)) != WAD;
        d2 = bound(d2, t.deltaPips(), 2_000);
        vm.prank(admin);
        t.setDelta(d2);
        if (t.multiplier(false, 0, s, _o(p1)) != WAD) assertTrue(before);
    }

    function testFuzz_setters_enforceBounds(int256 delta, uint256 k) public {
        GapTrigger t = new GapTrigger(admin, 3000, 0, 2e18);
        vm.startPrank(admin);
        if (delta >= t.MIN_DELTA_PIPS() && delta <= t.MAX_DELTA_PIPS()) {
            t.setDelta(delta);
            assertEq(t.deltaPips(), delta);
        } else {
            vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidDelta.selector, delta));
            t.setDelta(delta);
        }
        if (k >= WAD && k <= 2e18) {
            t.setMultiplier(k);
            assertEq(t.kWad(), k);
        } else {
            vm.expectRevert(abi.encodeWithSelector(GapTrigger.GapTrigger__InvalidMultiplier.selector, k));
            t.setMultiplier(k);
        }
        vm.stopPrank();
    }
}
