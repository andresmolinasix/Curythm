// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

import {HookConfig, NavBreakdown} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";

/// @notice E1 NAV (ARCHITECTURE §9): oracle-priced, LPMath-consistent, and fail-closed on a stale, held, invalid or
///         unreachable oracle and on a pool/oracle deviation beyond the bound.
contract StrategyManagerNavTest is StrategyManagerFixtures {
    using StateLibrary for IPoolManager;

    function setUp() public {
        deployAll();
        fundIdle(FUND_ETH, FUND_USDC);
    }

    // ================================================================== values

    function test_nav_idleOnly() public view {
        NavBreakdown memory b = sm.nav();
        assertEq(b.positionValue, 0);
        assertEq(b.idleUsdc, FUND_USDC);
        assertEq(b.idleEthValue, FUND_ETH * oraclePrice() / 1e30);
        assertEq(b.hedgeEquity, 0);
        assertEq(b.marginInTransit, 0);
        assertEq(b.accruedCosts, 0);
        assertEq(b.total, b.idleUsdc + b.idleEthValue);
        assertEq(sm.totalNav(), b.total);
    }

    function test_nav_matchesLPMath() public {
        addRange();
        (uint256 positionValue, uint256 idleEthValue, uint256 total) = expectedNav();
        NavBreakdown memory b = sm.nav();
        assertGt(b.positionValue, 0);
        assertEq(b.positionValue, positionValue);
        assertEq(b.idleEthValue, idleEthValue);
        assertEq(b.idleUsdc, sm.idleUsdc());
        assertEq(b.total, total);
        assertEq(sm.totalNav(), total);
    }

    /// @notice Moving liquidity between idle and the position doesn't change NAV beyond rounding.
    function test_nav_conservedByAddAndRemove() public {
        uint256 n0 = sm.totalNav();
        addRange();
        uint256 n1 = sm.totalNav();
        sm.exposed_removeLiquidity(RANGE_LIQUIDITY);
        uint256 n2 = sm.totalNav();
        assertApproxEqAbs(n1, n0, 2, "add");
        assertApproxEqAbs(n2, n0, 2, "remove");
        assertLe(n2, n0, "rounding never creates value");
    }

    /// @notice T6: NAV ignores the pool price. A swap that moves the pool (within the bound) leaves NAV unchanged; an
    ///         oracle move changes it exactly as LPMath says.
    function test_nav_usesOraclePrice() public {
        addRange();
        uint256 n0 = sm.totalNav();
        uint160 sp0 = poolSqrtPrice();
        swap(alice, true, -0.01 ether);
        assertTrue(poolSqrtPrice() != sp0, "pool moved");
        assertEq(sm.totalNav(), n0, "pool price not used");

        setOraclePrice(oraclePrice() * 10_030 / 10_000);
        (,, uint256 total) = expectedNav();
        assertEq(sm.totalNav(), total);
        assertGt(total, n0, "ETH worth more");
    }

    /// @notice An oracle timestamp in the future (bounded by the oracle's maxFutureDrift) counts as age 0.
    function test_nav_futureOracleTimestampNotStale() public {
        setOraclePriceAt(oraclePrice(), block.timestamp + 1);
        sm.totalNav();
    }

    // ================================================================== staleness (hook maxOracleAge, 360 s)

    function test_nav_revertsWhenStale_boundary() public {
        vm.warp(block.timestamp + 360);
        sm.totalNav();
        vm.warp(block.timestamp + 1);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.nav();
    }

    /// @notice One source: NAV staleness follows the hook's `maxOracleAge`.
    function test_nav_followsHookMaxOracleAge() public {
        HookConfig memory c = defaultHookConfig();
        c.maxOracleAge = 600;
        curatedHook.setConfig(c);
        vm.warp(block.timestamp + 600);
        sm.totalNav();
        vm.warp(block.timestamp + 1);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();
    }

    // ================================================================== held update (A4)

    /// @notice T2 / A4: while the oracle holds a bound-rejected update, NAV (so deposit and withdraw) reverts
    ///         `StrategyManager__OracleStale()` even though the stored price is fresh; it recovers once cleared.
    function test_nav_revertsWhileHeld() public {
        heldOracle.setHeldSince(block.timestamp);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.nav();
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();

        heldOracle.setHeldSince(0);
        sm.totalNav();
    }

    // ================================================================== invalid / unreachable oracle (fail-closed)

    function test_nav_revertsWhenOraclePriceZero() public {
        oracle.setPrice(0, block.timestamp);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();
    }

    function test_nav_revertsWhenOracleNeverUpdated() public {
        oracle.setPrice(oraclePrice(), 0);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();
    }

    function test_nav_revertsWhenOracleSqrtPriceOutOfDomain() public {
        oracle.setSqrtPrice(0);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();
        oracle.setSqrtPrice(uint256(type(uint160).max));
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.totalNav();
    }

    function test_nav_failClosed_hookConfigReverts() public {
        vm.mockCallRevert(address(curatedHook), abi.encodeWithSelector(ICuratedHook.config.selector), "hook down");
        vm.expectRevert(bytes("hook down"));
        sm.totalNav();
    }

    function test_nav_failClosed_oracleReadReverts() public {
        vm.mockCallRevert(address(oracle), abi.encodeWithSelector(IPriceOracle.read.selector), "oracle down");
        vm.expectRevert(bytes("oracle down"));
        sm.totalNav();
    }

    /// @notice Pins the pre-A4 behaviour accepted by the integrator: an oracle without `heldSince()` (today's
    ///         PriceOracle) makes NAV revert. A4 merges before lane E's PR, and nothing deploys before then.
    function test_nav_failClosed_oracleWithoutHeldSince() public {
        MockPriceOracle plain = new MockPriceOracle();
        plain.setPrice(oraclePrice(), block.timestamp);
        plain.setSqrtPrice(oracleSqrtPrice());
        curatedHook.setOracle(IPriceOracle(address(plain)));
        vm.expectRevert();
        sm.totalNav();
    }

    // ================================================================== pool / oracle deviation

    function test_nav_revertsOnPoolOracleDeviation() public {
        setOracleOffsetBps(-101);
        uint160 sp = poolSqrtPrice();
        uint256 dev = sm.exposed_deviationBps(sp, oracleSqrtPrice());
        assertGt(dev, 100);
        vm.expectRevert(
            abi.encodeWithSelector(
                IStrategyManager.StrategyManager__PoolOracleDeviation.selector,
                LPMath.priceWadFromSqrtPriceX96(sp),
                oraclePrice(),
                100
            )
        );
        sm.totalNav();
    }

    /// @notice The bound follows `setRangeConfig`: the same state passes once the bound covers the deviation.
    function test_nav_deviationBoundary() public {
        setOracleOffsetBps(200);
        uint256 dev = sm.exposed_deviationBps(poolSqrtPrice(), oracleSqrtPrice());
        setDeviationBound(dev - 1);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__PoolOracleDeviation.selector);
        sm.totalNav();
        setDeviationBound(dev);
        sm.totalNav();
    }

    // ================================================================== deviation math

    function test_deviationBps_knownValues() public view {
        uint160 s = oracleSqrtPrice();
        assertEq(sm.exposed_deviationBps(s, s), 0);
        // An uninitialized pool (sqrtPrice 0) reads as −100 %.
        assertEq(sm.exposed_deviationBps(0, s), 10_000);
        // Saturates instead of overflowing for a pool ≥ 1e18 × the oracle sqrt price.
        assertEq(sm.exposed_deviationBps(type(uint160).max, 1), type(uint256).max);
    }
}
