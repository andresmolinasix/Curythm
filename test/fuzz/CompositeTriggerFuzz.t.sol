// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {CounterMoveDiscount} from "../../src/CounterMoveDiscount.sol";
import {GapTrigger} from "../../src/GapTrigger.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {LastMove, OracleState, WAD} from "../../src/interfaces/CuratedTypes.sol";

/// @notice B3: CompositeTrigger equals each accepted single-rule contract (B1 TimeWindowTrigger, B2 GapTrigger) and
///         CounterMoveDiscount rule by rule, and with all rules on equals the owner combination of the three.
contract CompositeTriggerFuzzTest is Test {
    address internal admin = makeAddr("timelock");

    struct Cfg {
        uint256 w;
        uint256 moveBps;
        uint256 twK;
        uint256 fee;
        int256 delta;
        uint256 gapK;
        uint256 cmW;
        uint256 cmMoveBps;
        uint256 disc;
    }

    struct Swap {
        bool zeroForOne;
        uint160 sqrtP;
        OracleState o;
    }

    function _window(uint256 seed) internal pure returns (uint256) {
        uint256[4] memory ws = [uint256(1), 2, 5, 12];
        return ws[seed % 4];
    }

    /// @dev `strict` makes every k > 1x and the discount < 1x so "fired" ⇔ "result ≠ 1x" for the single contracts.
    function _cfg(uint256 seed, bool strict) internal pure returns (Cfg memory c) {
        uint256 lo = strict ? WAD + 1 : WAD;
        c.w = _window(seed);
        c.moveBps = bound(uint256(keccak256(abi.encode(seed, 1))), 1, 50);
        c.twK = bound(uint256(keccak256(abi.encode(seed, 2))), lo, 2e18);
        c.fee = bound(uint256(keccak256(abi.encode(seed, 3))), 1, 10_000);
        c.delta = bound(int256(uint256(keccak256(abi.encode(seed, 4)))), -1_000, 2_000);
        c.gapK = bound(uint256(keccak256(abi.encode(seed, 5))), lo, 2e18);
        c.cmW = _window(seed >> 8);
        c.cmMoveBps = bound(uint256(keccak256(abi.encode(seed, 6))), 1, 50);
        c.disc = bound(uint256(keccak256(abi.encode(seed, 7))), 0.8e18, strict ? WAD - 1 : WAD);
    }

    /// @dev Realistic-but-edgy swap: prices around the pool, moves around the window and size thresholds; also
    ///      invalid values (direction outside ±1, zero price) with some probability.
    function _swap(uint256 seed, uint256 nowTs) internal pure returns (Swap memory s) {
        s.zeroForOne = seed & 1 == 1;
        uint256 r = uint256(keccak256(abi.encode(seed, "s")));
        s.sqrtP = uint160(bound(r, uint256(1 << 96) / 1e6, uint256(1 << 96) / 1e3));
        uint256 pool = (uint256(s.sqrtP) * s.sqrtP >> 96) * 1e30 >> 96;
        // P_ref within ±2 % of the pool, or 0 one time in 16
        uint256 dev = bound(uint256(keccak256(abi.encode(seed, "p"))), 0, 400); // 0 … 4 %
        s.o.price = (seed >> 4) % 16 == 0 ? 0 : pool * (10_000 + dev) / 10_200;
        int256[5] memory dirs = [int256(1), -1, 0, 2, -1];
        s.o.lastMove.direction = dirs[(seed >> 8) % 5];
        s.o.lastMove.sizeBps = bound(uint256(keccak256(abi.encode(seed, "z"))), 0, 60);
        uint256 age = bound(uint256(keccak256(abi.encode(seed, "a"))), 0, 30);
        s.o.lastMove.timestamp = (seed >> 12) % 32 == 0 ? 0 : nowTs - age;
        s.o.timestamp = nowTs;
    }

    function _composite(Cfg memory c, bool tw, bool gap, bool cm) internal returns (CompositeTrigger t) {
        t = new CompositeTrigger(admin, c.fee, c.delta);
        vm.startPrank(admin);
        t.setTimeWindowRule(tw, c.w, c.moveBps, c.twK);
        t.setGapRule(gap, c.delta, c.gapK);
        t.setCounterMoveRule(cm, c.cmW, c.cmMoveBps, c.disc);
        vm.stopPrank();
    }

    function _singles(Cfg memory c) internal returns (TimeWindowTrigger tw, GapTrigger gap, CounterMoveDiscount cm) {
        tw = new TimeWindowTrigger(admin, c.w, c.moveBps, c.twK);
        gap = new GapTrigger(admin, c.fee, c.delta, c.gapK);
        cm = new CounterMoveDiscount(admin);
        vm.startPrank(admin);
        cm.setEnabled(true);
        cm.setWindow(c.cmW);
        cm.setMoveBps(c.cmMoveBps);
        cm.setDiscount(c.disc);
        vm.stopPrank();
    }

    function _at(uint256 nowSeed) internal returns (uint256 nowTs) {
        nowTs = bound(nowSeed, 1_000, type(uint40).max);
        vm.warp(nowTs);
    }

    // ================================================================== equivalence, one rule on

    function testFuzz_onlyTimeWindow_equalsB1(uint256 cfgSeed, uint256 swapSeed, uint256 nowSeed) public {
        uint256 nowTs = _at(nowSeed);
        Cfg memory c = _cfg(cfgSeed, false);
        Swap memory s = _swap(swapSeed, nowTs);
        CompositeTrigger t = _composite(c, true, false, false);
        (TimeWindowTrigger tw,,) = _singles(c);
        assertEq(t.multiplier(s.zeroForOne, 0, s.sqrtP, s.o), tw.multiplier(s.zeroForOne, 0, s.sqrtP, s.o));
    }

    function testFuzz_onlyGap_equalsB2(uint256 cfgSeed, uint256 swapSeed, uint256 nowSeed) public {
        uint256 nowTs = _at(nowSeed);
        Cfg memory c = _cfg(cfgSeed, false);
        Swap memory s = _swap(swapSeed, nowTs);
        CompositeTrigger t = _composite(c, false, true, false);
        (, GapTrigger gap,) = _singles(c);
        assertEq(t.multiplier(s.zeroForOne, 0, s.sqrtP, s.o), gap.multiplier(s.zeroForOne, 0, s.sqrtP, s.o));
    }

    function testFuzz_onlyCounterMove_equalsCounterMoveDiscount(uint256 cfgSeed, uint256 swapSeed, uint256 nowSeed)
        public
    {
        uint256 nowTs = _at(nowSeed);
        Cfg memory c = _cfg(cfgSeed, false);
        Swap memory s = _swap(swapSeed, nowTs);
        CompositeTrigger t = _composite(c, false, false, true);
        (,, CounterMoveDiscount cm) = _singles(c);
        assertEq(t.multiplier(s.zeroForOne, 0, s.sqrtP, s.o), cm.multiplier(s.zeroForOne, 0, s.sqrtP, s.o));
    }

    /// @dev Gap with arbitrary (also extreme) sqrtPrice and price, against B2.
    function testFuzz_onlyGap_equalsB2_anyPrices(uint256 cfgSeed, bool zfo, uint160 sqrtP, uint256 price) public {
        Cfg memory c = _cfg(cfgSeed, false);
        CompositeTrigger t = _composite(c, false, true, false);
        (, GapTrigger gap,) = _singles(c);
        OracleState memory o;
        o.price = price;
        assertEq(t.multiplier(zfo, 0, sqrtP, o), gap.multiplier(zfo, 0, sqrtP, o));
    }

    // ================================================================== all rules: owner combination of the singles

    function testFuzz_allRules_equalsOwnerCombinationOfSingles(uint256 cfgSeed, uint256 swapSeed, uint256 nowSeed)
        public
    {
        uint256 nowTs = _at(nowSeed);
        Cfg memory c = _cfg(cfgSeed, true);
        Swap memory s = _swap(swapSeed, nowTs);
        CompositeTrigger t = _composite(c, true, true, true);
        (TimeWindowTrigger tw, GapTrigger gap, CounterMoveDiscount cm) = _singles(c);
        uint256 a = tw.multiplier(s.zeroForOne, 0, s.sqrtP, s.o);
        uint256 b = gap.multiplier(s.zeroForOne, 0, s.sqrtP, s.o);
        uint256 d = cm.multiplier(s.zeroForOne, 0, s.sqrtP, s.o);
        uint256 want;
        if (a != WAD || b != WAD) want = a > b ? a : b;
        else if (d != WAD) want = d;
        else want = WAD;
        uint256 got = t.multiplier(s.zeroForOne, 0, s.sqrtP, s.o);
        assertEq(got, want);
        if (got < WAD) assertTrue(a == WAD && b == WAD, "discounted a surcharged swap");
    }

    // ================================================================== fail-open

    function testFuzz_neverReverts_anyInput(
        uint256 cfgSeed,
        uint8 enabledBits,
        bool zfo,
        int256 amount,
        uint160 sqrtP,
        OracleState memory o,
        uint256 nowTs
    ) public {
        Cfg memory c = _cfg(cfgSeed, false);
        CompositeTrigger t = _composite(c, enabledBits & 1 != 0, enabledBits & 2 != 0, enabledBits & 4 != 0);
        vm.warp(nowTs);
        uint256 got = t.multiplier(zfo, amount, sqrtP, o);
        assertTrue(got == WAD || got == c.twK || got == c.gapK || got == c.disc);
    }

    function testFuzz_counterMove_neverReverts_neverAboveOne(bool on, bool zfo, OracleState memory o, uint256 nowTs)
        public
    {
        CounterMoveDiscount cm = new CounterMoveDiscount(admin);
        vm.startPrank(admin);
        cm.setEnabled(on);
        cm.setDiscount(0.85e18);
        vm.stopPrank();
        vm.warp(nowTs);
        uint256 got = cm.multiplier(zfo, 0, 0, o);
        assertTrue(got == WAD || (on && got == 0.85e18));
    }

    // ================================================================== setter bounds

    function testFuzz_compositeSetters_enforceBounds(uint256 w, uint256 mb, uint256 k, int256 d, uint256 disc) public {
        CompositeTrigger t = new CompositeTrigger(admin, 3000, 0);
        bool okMove = (w == 1 || w == 2 || w == 5 || w == 12) && mb >= 1 && mb <= 50;
        bool okK = k >= WAD && k <= 2e18;
        bool okD = d >= -1_000 && d <= 2_000;
        bool okDisc = disc >= 0.8e18 && disc <= WAD;
        vm.startPrank(admin);
        if (!(okMove && okK)) vm.expectRevert();
        t.setTimeWindowRule(true, w, mb, k);
        if (!(okD && okK)) vm.expectRevert();
        t.setGapRule(true, d, k);
        if (!(okMove && okDisc)) vm.expectRevert();
        t.setCounterMoveRule(true, w, mb, disc);
        vm.stopPrank();
    }
}
