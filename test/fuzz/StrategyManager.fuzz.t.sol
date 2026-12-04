// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";

import {NavBreakdown, Position} from "../../src/interfaces/CuratedTypes.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";

/// @notice E1 fuzz: NAV vs LPMath across prices and ranges, the deviation math vs an exact reference, and the guard
///         on adds (reverts iff the deviation exceeds the bound).
contract StrategyManagerFuzzTest is StrategyManagerFixtures {
    function setUp() public {
        deployAll();
        fundIdle(FUND_ETH, FUND_USDC);
    }

    /// @notice NAV at any oracle price equals the raw-layer LPMath composition exactly, and the WAD-layer
    ///         `LPMath.value` (README §3.1) within 1e-9 relative + 2 units.
    function testFuzz_navAt_matchesLPMath(
        uint256 priceSeed,
        int24 lowerSeed,
        uint24 widthSeed,
        uint128 liquidity,
        uint256 idleEth_,
        uint256 idleUsdc_
    ) public {
        // USDC per ETH in [1, 1e6], ranges anywhere around it.
        int24 priceTick = int24(bound(int256(priceSeed), -345_400, -207_200));
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(priceTick);
        uint256 price = LPMath.priceWadFromSqrtPriceX96(sqrtP);
        int24 tickLower = int24(bound(lowerSeed, priceTick - 20_000, priceTick + 20_000));
        int24 tickUpper = tickLower + int24(uint24(bound(widthSeed, 1, 20_000)));
        liquidity = uint128(bound(liquidity, 1, 1e24));
        idleEth_ = bound(idleEth_, 0, 1e30);
        idleUsdc_ = bound(idleUsdc_, 0, 1e18);

        sm.exposed_setState(
            Position({tickLower: tickLower, tickUpper: tickUpper, liquidity: liquidity, salt: bytes32(0)}),
            idleEth_,
            idleUsdc_
        );
        NavBreakdown memory b = sm.exposed_navAt(price, sqrtP);

        (uint256 a0, uint256 a1) = LPMath.amountsRaw(sqrtP, tickLower, tickUpper, liquidity);
        assertEq(b.positionValue, Math.mulDiv(a0, price, 1e30) + a1, "raw layer");
        assertEq(b.idleEthValue, Math.mulDiv(idleEth_, price, 1e30));
        assertEq(b.idleUsdc, idleUsdc_);
        assertEq(b.total, b.positionValue + b.idleEthValue + b.idleUsdc);

        uint256 pa = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(tickLower));
        uint256 pb = LPMath.priceWadFromSqrtPriceX96(TickMath.getSqrtPriceAtTick(tickUpper));
        if (pa < pb && pa > 0) {
            uint256 wad = LPMath.value(uint256(liquidity) * LPMath.LIQUIDITY_RAW_TO_WAD, price, pa, pb) / 1e12;
            // Two rounding paths (raw SqrtPriceMath vs WAD √): 1e-9 relative plus 2 units of 1e-6 USDC.
            assertApproxEqAbs(b.positionValue, wad, wad / 1e9 + 2, "WAD layer");
        }
    }

    /// @notice Regression (local fuzz, 2026-12-03, seed 0x4444): a 44-unit position value vs 45 in the WAD layer
    ///         failed a relative-only tolerance; the analytical bound is 1e-9 relative + 2 units (rounding of two
    ///         independent paths, each < 1 unit at this size).
    function test_regression_navWadLayerSmallValue_20261203() public {
        testFuzz_navAt_matchesLPMath(0, 0, 3608, 273_658_170, 0, 0);
    }

    /// @notice The deviation in bps (rounded up) is within [exact, exact + 2] of |P_pool / P_oracle − 1|.
    function testFuzz_deviationBps_matchesExact(uint256 so, uint256 ratioPpm) public view {
        so = bound(so, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE / 4);
        ratioPpm = bound(ratioPpm, 250_000, 4_000_000); // pool sqrt price in [so/4, 4·so]
        uint256 sp = Math.mulDiv(so, ratioPpm, 1_000_000);
        uint256 diff = sp > so ? sp - so : so - sp;
        // |sp² − so²| / so² = diff·(sp + so) / so², floored twice.
        uint256 exactFloor = FullMath.mulDiv(FullMath.mulDiv(diff, sp + so, so), 10_000, so);
        uint256 dev = sm.exposed_deviationBps(uint160(sp), so);
        assertGe(dev, exactFloor);
        assertLe(dev, exactFloor + 2);
    }

    /// @notice An add reverts with PoolOracleDeviation iff the deviation exceeds the bound; otherwise it succeeds.
    function testFuzz_add_revertsIffDeviationAboveBound(int256 offsetBps, uint256 boundBps) public {
        offsetBps = bound(offsetBps, -600, 600);
        boundBps = bound(boundBps, 50, 500);
        setOracleOffsetBps(offsetBps);
        setDeviationBound(boundBps);
        uint256 dev = sm.exposed_deviationBps(poolSqrtPrice(), oracleSqrtPrice());
        if (dev > boundBps) {
            vm.expectPartialRevert(IStrategyManager.StrategyManager__PoolOracleDeviation.selector);
            addRange();
        } else {
            addRange();
            assertEq(sm.activePosition().liquidity, RANGE_LIQUIDITY);
        }
    }

    /// @notice NAV ignores pool moves: after any swap that keeps the pool inside the bound NAV changes only by the
    ///         fees the swap paid the position (valued at the unchanged oracle price); outside it, NAV reverts.
    function testFuzz_nav_poolMovesDontChangeNav(bool zeroForOne, uint256 amount) public {
        addRange();
        uint256 n0 = sm.totalNav();
        amount = zeroForOne ? bound(amount, 1e9, 0.05 ether) : bound(amount, 1, 150e6);
        swap(alice, zeroForOne, -int256(amount));
        uint256 dev = sm.exposed_deviationBps(poolSqrtPrice(), oracleSqrtPrice());
        if (dev > 100) {
            vm.expectPartialRevert(IStrategyManager.StrategyManager__PoolOracleDeviation.selector);
            sm.totalNav();
        } else {
            (uint256 f0, uint256 f1) = sm.uncollectedFees();
            assertApproxEqAbs(sm.totalNav(), n0 + f0 * oraclePrice() / 1e30 + f1, 1);
        }
    }

    /// @notice Regression (local fuzz, 2026-12-03, seed 0x4444, after fees joined NAV): a 334-unit USDC swap paid
    ///         1 unit of fee, so NAV moved by exactly that fee; the old "NAV unchanged" expectation predates live fees.
    function test_regression_navPoolMoveFee_20261203() public {
        testFuzz_nav_poolMovesDontChangeNav(false, 334);
    }

    /// @notice Over any swap sequence: the live fee view equals what removal collects (≤ 1 wei per token), and NAV
    ///         (oracle anchored on the pool) doesn't jump at collection.
    function testFuzz_fees_matchCollectionOverSwapSequence(uint256 seed, uint8 n) public {
        addRange();
        n = uint8(bound(n, 1, 8));
        for (uint256 i; i < n; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            bool zeroForOne = r & 1 == 0;
            uint256 amount = zeroForOne ? bound(r >> 1, 1e9, 0.02 ether) : bound(r >> 1, 1, 60e6);
            swap(i % 2 == 0 ? alice : bob, zeroForOne, -int256(amount));
        }
        (uint256 f0, uint256 f1) = sm.uncollectedFees();
        anchorOracleToPool();
        uint256 nBefore = sm.totalNav();
        (uint256 p0, uint256 p1) = LPMath.amountsRaw(poolSqrtPrice(), RANGE_LOWER, RANGE_UPPER, RANGE_LIQUIDITY);
        BalanceDelta d = sm.exposed_removeLiquidity(RANGE_LIQUIDITY);
        assertApproxEqAbs(uint256(int256(d.amount0())) - p0, f0, 1, "ETH fees");
        assertApproxEqAbs(uint256(int256(d.amount1())) - p1, f1, 1, "USDC fees");
        assertApproxEqAbs(sm.totalNav(), nBefore, 2, "no jump at collection");
    }
}
