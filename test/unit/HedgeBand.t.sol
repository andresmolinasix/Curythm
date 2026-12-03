// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {
    HedgeIntent,
    HookConfig,
    Position,
    RISK_FLAG_HEDGE_NEEDED,
    RiskUpdate,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {HedgeBand} from "../../src/libraries/HedgeBand.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";
import {MockCuratedHook} from "../mocks/MockCuratedHook.sol";

/// @notice Test-only stand-in for the StrategyManager's hedge coupling (IStrategyManager: "every re-centre, pull and
///         restore is followed by HedgeIntentRaised"): push the new position, then emit the intent from the engine.
///         The real emission is asserted in E1–E4.
contract StrategyCouplingHarness is ICuratedEvents {
    IRiskEngine public immutable engine;

    constructor(IRiskEngine engine_) {
        engine = engine_;
    }

    function recentre(Position calldata p, uint256 idleEth, uint160 sqrtPriceX96) external {
        _pushAndRaise(p, idleEth, sqrtPriceX96);
    }

    function pull(uint256 idleEth, uint160 sqrtPriceX96) external {
        _pushAndRaise(Position(0, 0, 0, bytes32(0)), idleEth, sqrtPriceX96);
    }

    function restore(Position calldata p, uint256 idleEth, uint160 sqrtPriceX96) external {
        _pushAndRaise(p, idleEth, sqrtPriceX96);
    }

    function _pushAndRaise(Position memory p, uint256 idleEth, uint160 sqrtPriceX96) internal {
        engine.setPosition(p, idleEth);
        (, HedgeIntent memory intent) = HedgeBand.fromEngine(engine, sqrtPriceX96);
        emit HedgeIntentRaised(intent);
    }
}

/// @notice C3: the hedge-band rule, the intent builders, and re-centre coupling against the real RiskEngine.
contract HedgeBandTest is Test {
    int24 internal constant TL = -198_060; // ≈ 2,505 USDC/ETH
    int24 internal constant TU = -194_700; // ≈ 3,505 USDC/ETH
    int24 internal constant T_SWAP = -196_000; // ≈ 3,078 USDC/ETH
    uint128 internal constant LIQ = 1e18;

    RiskEngine internal engine;
    MockCuratedHook internal hook;
    StrategyCouplingHarness internal strategy;
    address internal reporter = makeAddr("reporter");

    function setUp() public {
        engine = new RiskEngine(address(this), 0.5e18, 330);
        hook = new MockCuratedHook();
        HookConfig memory c;
        c.maxOracleAge = 360;
        hook.setConfig(c);
        strategy = new StrategyCouplingHarness(engine);
        engine.bind(address(hook), address(strategy), reporter);
    }

    function _swapAt(int24 tick) internal returns (RiskUpdate memory) {
        SwapRecord memory r;
        (r.amount1, r.feePips, r.oraclePrice) = (-1e6, 3000, 3000e18);
        (r.sqrtPriceX96After, r.tickAfter) = (TickMath.getSqrtPriceAtTick(tick), tick);
        vm.prank(address(hook));
        return engine.recordSwap(r);
    }

    // ------------------------------------------------------------------ the rule

    /// @dev gap = Δ_book + hedge; needed iff |gap| > band (strict), for short, long and zero hedges.
    function test_isNeeded_truthTable() public pure {
        int256 d = 3e18;
        uint256 band = 1e18;
        assertFalse(HedgeBand.isNeeded(d, -3e18, band), "fully hedged: gap 0");
        assertFalse(HedgeBand.isNeeded(d, -2e18, band), "under-hedged, gap == band");
        assertTrue(HedgeBand.isNeeded(d, -2e18 + 1, band), "under-hedged, gap > band");
        assertFalse(HedgeBand.isNeeded(d, -4e18, band), "over-hedged, gap == -band");
        assertTrue(HedgeBand.isNeeded(d, -4e18 - 1, band), "over-hedged, gap < -band");
        assertTrue(HedgeBand.isNeeded(d, 0, band), "unhedged");
        assertTrue(HedgeBand.isNeeded(d, 1e18, band), "long hedge adds to the gap");
        assertFalse(HedgeBand.isNeeded(0, 0, 0), "zero band, zero gap");
        assertTrue(HedgeBand.isNeeded(0, 1, 0), "zero band, any gap");
        assertTrue(HedgeBand.isNeeded(0, -1, 0));
    }

    function test_build_fields() public pure {
        HedgeIntent memory i = HedgeBand.build(5e18, -3e18, 1e18, 42);
        assertEq(i.deltaBook, 5e18);
        assertEq(i.hedgePosition, -3e18);
        assertEq(i.gap, 2e18, "gap = deltaBook + hedgePosition");
        assertEq(i.band, 1e18);
        assertEq(i.timestamp, 42);
    }

    // ------------------------------------------------------------------ hook side

    function test_fromUpdate_matchesEngineFlagAndStampsBlockTime() public {
        vm.prank(address(strategy));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 1e18);
        vm.warp(1_700_000_000);
        RiskUpdate memory u = _swapAt(T_SWAP);
        (bool needed, HedgeIntent memory i) = HedgeBand.fromUpdate(u);
        assertTrue(needed, "unhedged book");
        assertEq(needed, u.flags & RISK_FLAG_HEDGE_NEEDED != 0);
        assertEq(needed, HedgeBand.isNeeded(u.deltaBook, u.hedgePosition, u.band));
        assertEq(i.deltaBook, u.deltaBook);
        assertEq(i.hedgePosition, u.hedgePosition);
        assertEq(i.band, u.band);
        assertEq(i.gap, u.deltaBook + u.hedgePosition);
        assertEq(i.timestamp, 1_700_000_000);

        vm.prank(reporter);
        engine.setHedgePosition(-u.deltaBook); // hedged → no intent from the hook
        (needed,) = HedgeBand.fromUpdate(_swapAt(T_SWAP));
        assertFalse(needed);
    }

    // ------------------------------------------------------------------ strategy side: re-centre coupling

    /// @dev A re-centre is followed by HedgeIntentRaised carrying the new range's Δ against the old hedge.
    function test_coupling_recentre_raisesNewDelta() public {
        vm.prank(address(strategy));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 0);
        RiskUpdate memory u = _swapAt(T_SWAP);
        vm.prank(reporter);
        engine.setHedgePosition(-u.deltaBook); // book hedged before the re-centre

        // Re-centre to a range around the current tick: Δ changes, the old hedge is now off by the difference.
        Position memory centred = Position(T_SWAP - 1_500, T_SWAP + 1_500, LIQ, bytes32(0));
        uint160 s = TickMath.getSqrtPriceAtTick(T_SWAP);
        int256 newDelta = int256(LPMath.deltaRaw(s, centred.tickLower, centred.tickUpper, LIQ));
        uint256 band = FullMath.mulDiv(0.5e18, LPMath.valueRaw(s, centred.tickLower, centred.tickUpper, LIQ), 1e22);

        vm.expectEmit(address(strategy));
        emit ICuratedEvents.HedgeIntentRaised(HedgeBand.build(newDelta, -u.deltaBook, band, block.timestamp));
        strategy.recentre(centred, 0, s);
    }

    function test_coupling_recentre_insideBand_stillRaised() public {
        vm.prank(address(strategy));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 0);
        _swapAt(T_SWAP);
        uint160 s = TickMath.getSqrtPriceAtTick(T_SWAP);
        // Hedge exactly the post-re-centre Δ so the gap is 0 (inside the band): the intent is still emitted.
        Position memory same = Position(TL, TU, LIQ, bytes32(0));
        int256 d = int256(LPMath.deltaRaw(s, TL, TU, LIQ));
        vm.prank(reporter);
        engine.setHedgePosition(-d);
        vm.recordLogs();
        strategy.recentre(same, 0, s);
        assertEq(vm.getRecordedLogs().length, 2, "PositionSet + HedgeIntentRaised");
        (bool needed, HedgeIntent memory i) = HedgeBand.fromEngine(engine, s);
        assertFalse(needed);
        assertEq(i.gap, 0);
    }

    /// @dev Pull: no liquidity, Δ_book = idle ETH; the band (LP capital) drops to 0, so any idle ETH needs a hedge.
    function test_coupling_pull_deltaIsIdleEth() public {
        vm.prank(address(strategy));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 0);
        _swapAt(T_SWAP);
        uint160 s = TickMath.getSqrtPriceAtTick(T_SWAP);
        uint256 idle = 400e18;

        vm.expectEmit(address(strategy));
        emit ICuratedEvents.HedgeIntentRaised(HedgeBand.build(int256(idle), 0, 0, block.timestamp));
        strategy.pull(idle, s);
        (bool needed,) = HedgeBand.fromEngine(engine, s);
        assertTrue(needed);
    }

    function test_coupling_restore_raisesNewIntent() public {
        vm.prank(address(strategy));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 0);
        _swapAt(T_SWAP);
        uint160 s = TickMath.getSqrtPriceAtTick(T_SWAP);
        strategy.pull(400e18, s);

        Position memory restored = Position(T_SWAP - 1_500, T_SWAP + 1_500, LIQ, bytes32(0));
        int256 d = int256(LPMath.deltaRaw(s, restored.tickLower, restored.tickUpper, LIQ));
        uint256 band = FullMath.mulDiv(0.5e18, LPMath.valueRaw(s, restored.tickLower, restored.tickUpper, LIQ), 1e22);
        vm.expectEmit(address(strategy));
        emit ICuratedEvents.HedgeIntentRaised(HedgeBand.build(d, 0, band, block.timestamp));
        strategy.restore(restored, 0, s);
    }

    /// @dev Documents the band used on the strategy side (integrator decision: IRiskEngine.hedgeBand() as is). The
    ///      band follows the pushed position at once, but values it at the LAST SWAP's price, not at the re-centre
    ///      price passed to fromEngine. Δ_book uses the passed price.
    function test_coupling_bandValuedAtLastSwapPrice() public {
        vm.prank(address(strategy));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 0);
        _swapAt(T_SWAP);
        uint160 lastSwap = TickMath.getSqrtPriceAtTick(T_SWAP);
        uint160 later = TickMath.getSqrtPriceAtTick(T_SWAP + 500); // the pool moved, no swap recorded yet

        Position memory centred = Position(T_SWAP - 1_000, T_SWAP + 2_000, LIQ, bytes32(0));
        strategy.recentre(centred, 0, later);
        (, HedgeIntent memory i) = HedgeBand.fromEngine(engine, later);

        uint256 bandAtLastSwap =
            FullMath.mulDiv(0.5e18, LPMath.valueRaw(lastSwap, centred.tickLower, centred.tickUpper, LIQ), 1e22);
        uint256 bandAtLater =
            FullMath.mulDiv(0.5e18, LPMath.valueRaw(later, centred.tickLower, centred.tickUpper, LIQ), 1e22);
        assertEq(i.band, bandAtLastSwap, "new position, last swap's price");
        assertTrue(i.band != bandAtLater, "not the re-centre price");
        assertEq(i.deltaBook, int256(LPMath.deltaRaw(later, centred.tickLower, centred.tickUpper, LIQ)));

        // The next swap reprices the band.
        _swapAt(T_SWAP + 500);
        assertEq(engine.hedgeBand(), bandAtLater);
    }

    // ------------------------------------------------------------------ README §12 rebalancing fixture

    /// @dev vectors.json rebalancing t0–t4 with the library's rule: hedge (short, negative) moves to −Δ_book whenever
    ///      isNeeded(Δ_book, hedge, 0.5 ETH); the trade (positive = sell more) matches hedgeTradeEth within 0.1%.
    function test_fixture_rebalancingSteps() public view {
        string memory json = vm.readFile("test/fixtures/vectors.json");
        uint256 band = vm.parseUint(vm.parseJsonString(json, ".rebalancing.inputs.bandEth.wad"));
        int256 hedge;
        for (uint256 s; s < 5; ++s) {
            string memory step = string.concat(".rebalancing.steps[", vm.toString(s), "]");
            string[] memory names = vm.parseJsonStringArray(json, string.concat(step, ".positions"));
            LPMath.RangeWad[] memory ps = new LPMath.RangeWad[](names.length);
            for (uint256 k; k < names.length; ++k) {
                ps[k] = _fixturePosition(json, names[k]);
            }
            uint256 price = vm.parseUint(vm.parseJsonString(json, string.concat(step, ".P.wad")));
            int256 d = int256(LPMath.deltaBook(ps, price));
            int256 trade;
            if (HedgeBand.isNeeded(d, hedge, band)) {
                trade = d + hedge;
                hedge = -d;
            }
            int256 expected = vm.parseInt(vm.parseJsonString(json, string.concat(step, ".hedgeTradeEth.wad")));
            assertApproxEqRel(trade, expected, 0.001e18, step);
        }
    }

    function _fixturePosition(string memory json, string memory name) internal pure returns (LPMath.RangeWad memory) {
        for (uint256 i; i < 4; ++i) {
            string memory base = string.concat(".rebalancing.inputs.positions[", vm.toString(i), "]");
            if (keccak256(bytes(vm.parseJsonString(json, string.concat(base, ".name")))) != keccak256(bytes(name))) {
                continue;
            }
            uint256 pa = vm.parseUint(vm.parseJsonString(json, string.concat(base, ".Pa.wad")));
            uint256 pb = vm.parseUint(vm.parseJsonString(json, string.concat(base, ".Pb.wad")));
            uint256 l = LPMath.liquidityFromValue(
                vm.parseUint(vm.parseJsonString(json, string.concat(base, ".capitalUsdc.wad"))),
                vm.parseUint(vm.parseJsonString(json, string.concat(base, ".joinPrice.wad"))),
                pa,
                pb
            );
            return LPMath.RangeWad(l, pa, pb);
        }
        revert(string.concat("unknown position ", name));
    }
}
