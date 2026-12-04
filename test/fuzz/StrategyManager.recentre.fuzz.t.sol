// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {Position} from "../../src/interfaces/CuratedTypes.sol";
import {StrategyMath} from "../../src/libraries/StrategyMath.sol";

import {RecentreBase} from "../integration/StrategyManagerRecentre.t.sol";

/// @notice E2 fuzz: out-of-band re-centres over crash/rally prices and venue costs; band and edge-zone math.
contract StrategyManagerRecentreFuzzTest is RecentreBase {
    function setUp() public {
        _setUpBand();
    }

    /// @notice From the 3,500–4,000 band to any price outside it, at any venue cost up to 40 bps (bound 50):
    ///         the new range is `targetRange()`, the pool sits at the signed oracle price, NAV loses at most the venue
    ///         cost (plus 1 bp of sizing dust and rounding) and never gains, and the idle buffer is never spent.
    function testFuzz_recentre_outOfBand(uint256 priceSeed, uint256 costBps, bool rally) public {
        uint256 price = rally ? bound(priceSeed, 4200e18, 9000e18) : bound(priceSeed, 1000e18, 3400e18);
        costBps = bound(costBps, 0, 40);
        uint160 target = priceToSqrtPriceX96(price);
        if (rally) swap(alice, false, -int256(50_000_000e6), target, "");
        else swap(alice, true, -int256(5000 ether), target, "");
        setOraclePrice(price);
        _setAdapterPrice(price, costBps);

        uint256 navBefore = sm.exposed_navAt(oraclePrice(), oracleSqrtPrice()).total;
        uint256 idleUsdcBefore = sm.idleUsdc();
        uint256 idleEthBefore = sm.idleEth();
        _recentre();

        Position memory p = sm.activePosition();
        (int24 tl, int24 tu) = sm.targetRange();
        assertEq(p.tickLower, tl);
        assertEq(p.tickUpper, tu);
        assertEq(poolSqrtPrice(), oracleSqrtPrice());
        uint256 navAfter = sm.totalNav();
        assertLe(navAfter, navBefore + 1, "never creates value");
        assertGe(navAfter, navBefore - navBefore * (costBps + 1) / 10_000, "loses at most the venue cost");
        assertGe(sm.idleUsdc(), idleUsdcBefore, "USDC buffer untouched");
        assertGe(sm.idleEth(), idleEthBefore, "ETH idle untouched");
        (bool needed,) = sm.shouldRecentre();
        assertFalse(needed);
    }

    /// @notice `targetRangeAt` is the tightest tick-spacing-aligned band that contains [P·(1 − wb), P·(1 + wa)]:
    ///         each edge is at or beyond its target, and one tick spacing inward would not be.
    function testFuzz_targetRange_tightestContainingBand(uint256 priceSeed, uint256 wb, uint256 wa) public pure {
        uint256 price = bound(priceSeed, 100e18, 100_000e18);
        wb = bound(wb, 100, 2000);
        wa = bound(wa, 100, 2000);
        uint160 sqrtP = priceToSqrtPriceX96(price);
        (int24 tl, int24 tu) = StrategyMath.targetRangeAt(sqrtP, wb, wa, 60);
        assertEq(tl % 60, 0);
        assertEq(tu % 60, 0);
        // Edge targets as sqrt prices (exact enough: 1e-12 relative).
        uint256 lowTarget = Math.mulDiv(sqrtP, Math.sqrt((10_000 - wb) * 1e32), 1e18);
        uint256 upTarget = Math.mulDiv(sqrtP, Math.sqrt((10_000 + wa) * 1e32), 1e18);
        assertLe(TickMath.getSqrtPriceAtTick(tl), lowTarget + lowTarget / 1e12, "lower edge at or below target");
        assertGt(TickMath.getSqrtPriceAtTick(tl + 60), lowTarget - lowTarget / 1e12, "lower edge tightest");
        assertGe(TickMath.getSqrtPriceAtTick(tu) + upTarget / 1e12, upTarget, "upper edge at or above target");
        assertLt(TickMath.getSqrtPriceAtTick(tu - 60), upTarget + upTarget / 1e12, "upper edge tightest");
    }

    /// @notice `inEdgeZone` matches P ≤ P_lower·(1 + b) or P ≥ P_upper·(1 − b) away from the boundary (±1e-9).
    function testFuzz_inEdgeZone_matchesDefinition(uint256 posSeed, uint256 b) public pure {
        int24 tl = 78_000;
        int24 tu = 78_900;
        b = bound(b, 1, 450);
        uint256 sl = TickMath.getSqrtPriceAtTick(tl);
        uint256 su = TickMath.getSqrtPriceAtTick(tu);
        uint256 sqrtP = bound(posSeed, sl + 1, su - 1);
        // Squared ratios in WAD: P/P_lower and P/P_upper.
        uint256 rl = Math.mulDiv(Math.mulDiv(sqrtP, 1e18, sl), sqrtP, sl);
        uint256 ru = Math.mulDiv(Math.mulDiv(sqrtP, 1e18, su), sqrtP, su);
        uint256 hiL = 1e18 + b * 1e14;
        uint256 loU = 1e18 - b * 1e14;
        vm.assume(_far(rl, hiL) && _far(ru, loU));
        bool expected = rl <= hiL || ru >= loU;
        assertEq(StrategyMath.inEdgeZone(sqrtP, tl, tu, b), expected);
    }

    function _far(uint256 x, uint256 edge) private pure returns (bool) {
        return (x > edge ? x - edge : edge - x) > 1e9;
    }
}
