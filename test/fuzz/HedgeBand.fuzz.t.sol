// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {
    HookConfig,
    Position,
    RISK_FLAG_HEDGE_NEEDED,
    RiskUpdate,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {HedgeBand} from "../../src/libraries/HedgeBand.sol";
import {MockCuratedHook} from "../mocks/MockCuratedHook.sol";

/// @notice C3 fuzz: the rule against a direct reference, and the hook-side builder against the real RiskEngine's flag.
contract HedgeBandFuzzTest is Test {
    RiskEngine internal engine;
    MockCuratedHook internal hook;
    address internal strategy = makeAddr("strategy");
    address internal reporter = makeAddr("reporter");

    function setUp() public {
        engine = new RiskEngine(address(this), 0.5e18, 330);
        hook = new MockCuratedHook();
        HookConfig memory c;
        c.maxOracleAge = 360;
        hook.setConfig(c);
        engine.bind(address(hook), strategy, reporter);
    }

    function testFuzz_isNeeded_matchesReference(uint128 deltaBook, int96 hedge, uint128 band) public pure {
        int256 gap = int256(uint256(deltaBook)) + int256(hedge);
        bool expected = gap > int256(uint256(band)) || gap < -int256(uint256(band));
        assertEq(HedgeBand.isNeeded(int256(uint256(deltaBook)), hedge, band), expected);
    }

    /// @dev fromUpdate's `needed` equals the RiskEngine's HEDGE_NEEDED bit and HedgeBand.isNeeded on the same numbers.
    function testFuzz_fromUpdate_agreesWithEngine(int24 tl, uint24 width, uint128 l, uint80 idle, int96 hedge, int24 t)
        public
    {
        tl = int24(bound(tl, -276_000, -161_000));
        int24 tu = tl + int24(uint24(bound(width, 1, 20_000)));
        vm.prank(strategy);
        engine.setPosition(Position(tl, tu, uint128(bound(l, 0, 1e27)), bytes32(0)), idle);
        vm.prank(reporter);
        engine.setHedgePosition(hedge);
        t = int24(bound(t, tl - 5000, tu + 5000));

        SwapRecord memory r;
        (r.amount1, r.feePips, r.oraclePrice) = (-1e6, 3000, 3000e18);
        (r.sqrtPriceX96After, r.tickAfter) = (TickMath.getSqrtPriceAtTick(t), t);
        vm.prank(address(hook));
        RiskUpdate memory u = engine.recordSwap(r);

        (bool needed,) = HedgeBand.fromUpdate(u);
        assertEq(needed, u.flags & RISK_FLAG_HEDGE_NEEDED != 0);
        assertEq(needed, HedgeBand.isNeeded(u.deltaBook, u.hedgePosition, u.band));
    }
}
