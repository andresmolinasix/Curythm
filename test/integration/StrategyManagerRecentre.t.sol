// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {Vm} from "forge-std/Vm.sol";

import {StrategyManager} from "../../src/StrategyManager.sol";
import {
    HedgeIntent,
    Position,
    RECENTRE_METHOD_A,
    RECENTRE_METHOD_B,
    RangeConfig,
    RecentreParams
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockSwapAdapter} from "../mocks/MockSwapAdapter.sol";
import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";
import {LaxSwapAdapter, ReentrantSwapAdapter, ReentrantVaultStub} from "../utils/TestSwapAdapters.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

/// @notice E2 base: pool and oracle at 3,750; a position on a 3,500–4,000 band (the BACKLOG case); swap adapter and
///         keeper wired. The idle balances left after the add are the "buffer" that a re-centre must not touch.
abstract contract RecentreBase is StrategyManagerFixtures {
    MockSwapAdapter internal adapter;
    int24 internal bandLower;
    int24 internal bandUpper;

    function _setUpBand() internal {
        _setUpBand(true);
    }

    function _setUpBand(bool wire) internal {
        deployAtPrice(3750e18);
        if (wire) {
            _wireAdapter(address(new MockSwapAdapter()));
            _setAdapterPrice(3750e18, 0);
        } else {
            sm.grantRole(Roles.KEEPER_ROLE, keeper);
        }
        fundIdle(100 ether, 1_000_000e6);
        bandLower = _floor(TickMath.getTickAtSqrtPrice(priceToSqrtPriceX96(3500e18)));
        bandUpper = _floor(TickMath.getTickAtSqrtPrice(priceToSqrtPriceX96(4000e18))) + 60;
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            poolSqrtPrice(),
            TickMath.getSqrtPriceAtTick(bandLower),
            TickMath.getSqrtPriceAtTick(bandUpper),
            10 ether,
            37_500e6
        );
        sm.exposed_addLiquidity(bandLower, bandUpper, l);
    }

    function _wireAdapter(address a) internal {
        adapter = MockSwapAdapter(payable(a));
        vm.deal(address(adapter), 100_000 ether);
        usdc.mint(address(adapter), 1_000_000_000e6);
        sm.setSwapAdapter(ISwapAdapter(address(adapter)));
        if (!sm.hasRole(Roles.KEEPER_ROLE, keeper)) sm.grantRole(Roles.KEEPER_ROLE, keeper);
    }

    /// @notice Adapter prices both directions at `priceWad` less `costBps`.
    function _setAdapterPrice(uint256 priceWad, uint256 costBps) internal {
        adapter.setRate(address(0), address(usdc), priceWad * (10_000 - costBps) / 10_000 / 1e12);
        adapter.setRate(address(usdc), address(0), Math.mulDiv(1e48, 10_000 - costBps, priceWad * 10_000));
    }

    function _params() internal view returns (RecentreParams memory) {
        return RecentreParams({minAmountOut: 0, swapData: "", deadline: vm.getBlockTimestamp()});
    }

    /// @notice Moves the pool price to `priceWad` with a price-limit swap (alice), and the oracle with it.
    function _moveTo(uint256 priceWad) internal {
        uint160 target = priceToSqrtPriceX96(priceWad);
        bool down = target < poolSqrtPrice();
        swap(alice, down, down ? -int256(5000 ether) : -int256(50_000_000e6), target, "");
        setOraclePrice(priceWad);
        _setAdapterPrice(priceWad, 0);
    }

    /// @notice The BACKLOG crash: arbitrage sells ETH into the band and pushes the pool below it (to 3,400, where it
    ///         has no liquidity; the position is all ETH); the oracle reads 1,670; external venue cost ≈ 6 bps.
    function _crashTo1670() internal {
        swap(alice, true, -1000 ether, priceToSqrtPriceX96(3400e18), "");
        setOraclePrice(1670e18);
        _setAdapterPrice(1670e18, 6);
    }

    function _recentre() internal {
        vm.prank(keeper);
        sm.recentre(_params());
    }

    function _upperEdgePrice() internal view returns (uint256) {
        return sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(bandUpper));
    }

    function _floor(int24 t) internal pure returns (int24) {
        int24 r = t % 60;
        return r < 0 ? t - r - 60 : t - r;
    }
}

/// @notice Out-of-band re-centre (reason 1), Method A, with the empty-pool reprice (owner, 2026-12-04, option (a)).
contract StrategyManagerRecentreTest is RecentreBase {
    function setUp() public {
        _setUpBand();
    }

    /// @notice BACKLOG E2: a 3,500–4,000 band with the price at 1,670 ends centred at 1,670.
    function test_recentre_fromOutOfRange_3500to4000_at1670() public {
        _crashTo1670();
        (bool needed, uint8 reason) = sm.shouldRecentre();
        assertTrue(needed);
        assertEq(reason, 1);
        uint256 navBefore = sm.exposed_navAt(oraclePrice(), oracleSqrtPrice()).total; // pool is off: bypass guard
        uint256 idleUsdcBefore = sm.idleUsdc();
        uint256 idleEthBefore = sm.idleEth();
        Position memory old = sm.activePosition();
        (uint256 fees0,) = sm.uncollectedFees();
        assertGt(fees0, 0, "the crash swap paid fees, re-deployed with the principal");

        _recentre();

        Position memory p = sm.activePosition();
        (int24 tl, int24 tu) = sm.targetRange();
        assertEq(p.tickLower, tl);
        assertEq(p.tickUpper, tu);
        assertGt(p.liquidity, 0);
        assertTrue(p.tickLower != old.tickLower);
        assertLt(TickMath.getSqrtPriceAtTick(tl), oracleSqrtPrice());
        assertGt(TickMath.getSqrtPriceAtTick(tu), oracleSqrtPrice());
        assertEq(poolSqrtPrice(), oracleSqrtPrice(), "empty pool repriced to the signed oracle price");
        (needed,) = sm.shouldRecentre();
        assertFalse(needed);

        uint256 navAfter = sm.totalNav(); // guard passes now
        assertLe(navAfter, navBefore, "never creates value");
        assertGe(navAfter, navBefore - navBefore * 7 / 10_000, "lost at most the swap cost");
        assertGe(sm.idleUsdc(), idleUsdcBefore, "USDC buffer untouched");
        assertGe(sm.idleEth(), idleEthBefore, "ETH idle untouched");
        assertEq(sm.lastRecentre(), vm.getBlockTimestamp());
    }

    /// @notice The removed capital is all ETH after the crash: about half is sold, at the oracle-bounded rate.
    function test_recentre_emitsRecentredAndHedgeIntent() public {
        _crashTo1670();
        vm.recordLogs();
        _recentre();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool sawRecentred;
        bool sawIntent;
        uint256 recentredAt;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(sm)) continue;
            if (logs[i].topics[0] == IStrategyManager.Recentred.selector) {
                (int24 ol, int24 ou, int24 nl, int24 nu, uint128 l, uint8 m, uint256 sin, uint256 sout) =
                    abi.decode(logs[i].data, (int24, int24, int24, int24, uint128, uint8, uint256, uint256));
                assertEq(ol, bandLower);
                assertEq(ou, bandUpper);
                Position memory p = sm.activePosition();
                assertEq(nl, p.tickLower);
                assertEq(nu, p.tickUpper);
                assertEq(l, p.liquidity);
                assertEq(m, RECENTRE_METHOD_A);
                assertGt(sin, 0, "ETH sold");
                assertApproxEqRel(sout, sin * 1670 * 9994 / 10_000 / 1e12, 1e15, "at the adapter rate");
                sawRecentred = true;
                recentredAt = i;
            } else if (logs[i].topics[0] == ICuratedEvents.HedgeIntentRaised.selector) {
                assertTrue(sawRecentred, "after Recentred");
                HedgeIntent memory h = abi.decode(logs[i].data, (HedgeIntent));
                assertEq(h.gap, h.deltaBook + h.hedgePosition);
                assertEq(h.timestamp, vm.getBlockTimestamp());
                sawIntent = true;
            }
        }
        assertTrue(sawRecentred && sawIntent);
    }

    function test_recentre_priceAboveBand_buysEthAndResetsApproval() public {
        _moveTo(4300e18); // position all USDC
        _recentre();
        assertEq(usdc.allowance(address(sm), address(adapter)), 0, "approval reset");
        Position memory p = sm.activePosition();
        assertLt(TickMath.getSqrtPriceAtTick(p.tickLower), oracleSqrtPrice());
        assertGt(TickMath.getSqrtPriceAtTick(p.tickUpper), oracleSqrtPrice());
    }

    function test_recentre_revertsWhenInRange() public {
        vm.expectRevert(IStrategyManager.StrategyManager__RecentreNotNeeded.selector);
        _recentre();
    }

    function test_recentre_revertsWithoutPosition() public {
        sm.exposed_removeLiquidity(sm.activePosition().liquidity);
        _crashTo1670();
        vm.expectRevert(IStrategyManager.StrategyManager__RecentreNotNeeded.selector);
        _recentre();
    }

    /// @notice T5: the oracle floor (adapter 1 % worse than the oracle, bound 50 bps) and the params floor.
    function test_recentre_revertsOnSlippage() public {
        _crashTo1670();
        _wireAdapter(address(new LaxSwapAdapter()));
        _setAdapterPrice(1670e18, 100);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        _recentre();

        _setAdapterPrice(1670e18, 0);
        RecentreParams memory rp = _params();
        rp.minAmountOut = type(uint128).max;
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        vm.prank(keeper);
        sm.recentre(rp);
    }

    /// @notice An adapter that reports 10× what it sends: the output is measured by balance difference.
    function test_recentre_overReportingAdapter_measuredByBalance() public {
        _crashTo1670();
        _wireAdapter(address(new LaxSwapAdapter()));
        _setAdapterPrice(1670e18, 100); // really pays 1 % below the oracle
        LaxSwapAdapter(payable(address(adapter))).setOverReport(10e18);
        vm.expectPartialRevert(IStrategyManager.StrategyManager__SlippageExceeded.selector);
        _recentre();
    }

    /// @notice T5: an expired deadline reverts.
    function test_recentre_revertsAfterDeadline() public {
        _crashTo1670();
        RecentreParams memory rp = _params();
        rp.deadline = vm.getBlockTimestamp() - 1;
        vm.expectRevert(IStrategyManager.StrategyManager__DeadlineExpired.selector);
        vm.prank(keeper);
        sm.recentre(rp);
    }

    function test_recentre_onlyKeeper() public {
        _crashTo1670();
        vm.expectPartialRevert(bytes4(keccak256("AccessControlUnauthorizedAccount(address,bytes32)")));
        vm.prank(alice);
        sm.recentre(_params());
    }

    /// @notice Method B is not built (E2 scope is Method A): `recentre` reverts while the config selects it.
    function test_recentre_methodB_notImplemented() public {
        RangeConfig memory c = sm.rangeConfig();
        c.method = RECENTRE_METHOD_B;
        sm.setRangeConfig(c);
        _crashTo1670();
        vm.expectRevert(StrategyManager.StrategyManager__NotImplemented.selector);
        _recentre();
    }

    /// @notice The re-add path needs a fresh, unheld oracle (option (a) constraint).
    function test_recentre_revertsWhenOracleStaleOrHeld() public {
        _crashTo1670();
        vm.warp(vm.getBlockTimestamp() + 361);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        _recentre();

        setOraclePrice(1670e18);
        heldOracle.setHeldSince(vm.getBlockTimestamp());
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        _recentre();
    }
}

/// @notice No swap adapter set: a re-centre that needs a swap reverts.
contract StrategyManagerRecentreNoAdapterTest is RecentreBase {
    function setUp() public {
        _setUpBand(false);
    }

    function test_recentre_revertsWithoutSwapAdapter() public {
        _crashTo1670Unwired();
        vm.expectRevert(StrategyManager.StrategyManager__SwapAdapterNotSet.selector);
        _recentre();
    }

    /// @notice Rally above the band: the USDC → ETH leg also needs the adapter.
    function test_recentre_rally_revertsWithoutSwapAdapter() public {
        swap(alice, false, -int256(50_000_000e6), priceToSqrtPriceX96(4300e18), "");
        setOraclePrice(4300e18);
        vm.expectRevert(StrategyManager.StrategyManager__SwapAdapterNotSet.selector);
        _recentre();
    }

    function _crashTo1670Unwired() internal {
        swap(alice, true, -1000 ether, priceToSqrtPriceX96(3400e18), "");
        setOraclePrice(1670e18);
    }
}

/// @notice Minimum interval between re-centres (default 5 min, timelock [60 s, 1 h]; provisional until I3).
contract StrategyManagerRecentreIntervalTest is RecentreBase {
    function setUp() public {
        _setUpBand();
    }

    function test_minInterval_defaultAndBoundary() public {
        assertEq(sm.minRecentreInterval(), 5 minutes);
        _crashTo1670();
        _recentre();
        uint256 t0 = sm.lastRecentre();

        // out of band again at once
        vm.warp(t0 + 5 minutes - 1);
        _moveTo(2100e18);
        (bool needed,) = sm.shouldRecentre();
        assertTrue(needed);
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__RecentreTooSoon.selector, t0 + 5 minutes)
        );
        _recentre();

        vm.warp(t0 + 5 minutes);
        setOraclePrice(2100e18);
        _recentre();
        assertEq(sm.lastRecentre(), t0 + 5 minutes);
    }

    function test_setMinRecentreInterval_boundsAndEvent() public {
        sm.setMinRecentreInterval(60);
        assertEq(sm.minRecentreInterval(), 60);
        vm.expectEmit(address(sm));
        emit StrategyManager.MinRecentreIntervalSet(1 hours);
        sm.setMinRecentreInterval(1 hours);
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        sm.setMinRecentreInterval(59);
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        sm.setMinRecentreInterval(1 hours + 1);
        vm.expectPartialRevert(bytes4(keccak256("AccessControlUnauthorizedAccount(address,bytes32)")));
        vm.prank(keeper);
        sm.setMinRecentreInterval(120);
    }

    function test_setSwapAdapter_codeRequiredAdminOnlyEmits() public {
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        sm.setSwapAdapter(ISwapAdapter(address(0)));
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        sm.setSwapAdapter(ISwapAdapter(alice));
        address a = address(new MockSwapAdapter());
        vm.expectEmit(address(sm));
        emit IStrategyManager.SwapAdapterSet(a);
        sm.setSwapAdapter(ISwapAdapter(a));
        assertEq(address(sm.swapAdapter()), a);
        vm.expectPartialRevert(bytes4(keccak256("AccessControlUnauthorizedAccount(address,bytes32)")));
        vm.prank(keeper);
        sm.setSwapAdapter(ISwapAdapter(a));
    }

    function test_receive_acceptsAdapterRejectsOthers() public {
        vm.deal(address(adapter), 1 ether);
        vm.prank(address(adapter));
        (bool ok,) = address(sm).call{value: 1}("");
        assertTrue(ok);
        vm.prank(alice);
        (ok,) = address(sm).call{value: 1}("");
        assertFalse(ok);
    }
}

/// @notice Hysteresis (reason 2): edge zone (`edgeBufferBps` = 50) and dwell (`edgeDwell` = 300 s); `pokeEdge`.
contract StrategyManagerEdgeDwellTest is RecentreBase {
    function setUp() public {
        _setUpBand();
    }

    /// @dev 30 bps inside the upper edge: in the 50 bps zone, still in band.
    function _toEdgeZone() internal {
        _moveTo(_upperEdgePrice() * 9970 / 10_000);
    }

    function test_pokeEdge_startsClearsAndEmits() public {
        assertEq(sm.edgeDwellSince(), 0);
        sm.pokeEdge(); // interior: no-op
        assertEq(sm.edgeDwellSince(), 0);

        _toEdgeZone();
        vm.expectEmit(false, false, false, false, address(sm));
        emit IStrategyManager.EdgeDwellStarted(0, 0);
        sm.pokeEdge();
        uint256 since = sm.edgeDwellSince();
        assertEq(since, vm.getBlockTimestamp());

        vm.warp(vm.getBlockTimestamp() + 10);
        setOraclePrice(oraclePrice());
        vm.recordLogs();
        sm.pokeEdge(); // still in zone: timer kept, no event
        assertEq(sm.edgeDwellSince(), since);
        assertEq(vm.getRecordedLogs().length, 0);

        _moveTo(3750e18);
        vm.expectEmit(false, false, false, false, address(sm));
        emit IStrategyManager.EdgeDwellCleared(0);
        sm.pokeEdge();
        assertEq(sm.edgeDwellSince(), 0);
    }

    function test_shouldRecentre_edgeDwell_elapses() public {
        _toEdgeZone();
        (bool needed, uint8 reason) = sm.shouldRecentre();
        assertFalse(needed, "zone without a timer");
        sm.pokeEdge();
        uint256 t0 = sm.edgeDwellSince();

        vm.warp(t0 + 299);
        setOraclePrice(oraclePrice());
        (needed,) = sm.shouldRecentre();
        assertFalse(needed, "dwell not elapsed");
        vm.expectRevert(IStrategyManager.StrategyManager__RecentreNotNeeded.selector);
        _recentre();

        vm.warp(t0 + 300);
        setOraclePrice(oraclePrice());
        (needed, reason) = sm.shouldRecentre();
        assertTrue(needed);
        assertEq(reason, 2);
    }

    /// @notice A timer started earlier doesn't count while the price is back in the interior (not yet poked).
    function test_shouldRecentre_interiorIgnoresStaleTimer() public {
        _toEdgeZone();
        sm.pokeEdge();
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        _moveTo(3750e18);
        (bool needed,) = sm.shouldRecentre();
        assertFalse(needed);
    }

    function test_shouldRecentre_zeroDwell_immediate() public {
        RangeConfig memory c = sm.rangeConfig();
        c.edgeDwell = 0;
        sm.setRangeConfig(c);
        _toEdgeZone();
        (bool needed, uint8 reason) = sm.shouldRecentre();
        assertTrue(needed);
        assertEq(reason, 2);
    }

    function test_shouldRecentre_zeroBuffer_noEdgeZone() public {
        RangeConfig memory c = sm.rangeConfig();
        c.edgeBufferBps = 0;
        c.edgeDwell = 0;
        sm.setRangeConfig(c);
        _toEdgeZone();
        (bool needed,) = sm.shouldRecentre();
        assertFalse(needed);
    }

    /// @notice In-band re-centre after the dwell: centred at the oracle, timer cleared, NAV within the swap cost.
    function test_recentre_edgeDwell_centresAndClearsTimer() public {
        _toEdgeZone();
        sm.pokeEdge();
        vm.warp(vm.getBlockTimestamp() + 300);
        setOraclePrice(oraclePrice());
        uint256 navBefore = sm.totalNav();
        uint256 idleUsdcBefore = sm.idleUsdc();

        vm.expectEmit(false, false, false, false, address(sm));
        emit IStrategyManager.EdgeDwellCleared(0);
        _recentre();

        assertEq(sm.edgeDwellSince(), 0);
        Position memory p = sm.activePosition();
        (int24 tl, int24 tu) = sm.targetRange();
        assertEq(p.tickLower, tl);
        assertEq(p.tickUpper, tu);
        (bool needed,) = sm.shouldRecentre();
        assertFalse(needed);
        uint256 navAfter = sm.totalNav();
        assertApproxEqAbs(navAfter, navBefore, navBefore / 10_000, "adapter at the oracle: NAV within 1 bp");
        assertGe(sm.idleUsdc(), idleUsdcBefore);
    }

    function test_pokeEdge_revertsWhenStale() public {
        vm.warp(vm.getBlockTimestamp() + 361);
        vm.expectRevert(IStrategyManager.StrategyManager__OracleStale.selector);
        sm.pokeEdge();
    }
}

/// @notice A malicious swap adapter re-enters during `adapter.swap` (Slither reentrancy-balance, integrator CHANGES
///         E2 item 3): through the vault into `onDeposit` (the double-count path: a deposit inside the swap would be
///         counted by `onDeposit` and again in the swap's balance difference) and `payWithdrawal`, and straight back
///         into `recentre`. Each reverts on the shared nonReentrant lock, the whole re-centre reverts, and the idle
///         books still equal the real balances.
contract StrategyManagerReentrancyTest is RecentreBase {
    ReentrantSwapAdapter internal evil;
    ReentrantVaultStub internal reentrantVault;

    function setUp() public {
        _setUpBand();
        // Swap the fixture's VaultStub code for a vault with deposit/withdraw (same address, so still bound).
        reentrantVault = new ReentrantVaultStub(address(sm), IERC20(address(usdc)));
        vm.etch(smVault, address(reentrantVault).code);
        evil = new ReentrantSwapAdapter();
        vm.deal(address(evil), 100_000 ether);
        usdc.mint(address(evil), 1_000_000_000e6);
        evil.approveToken(address(usdc), smVault);
        sm.setSwapAdapter(ISwapAdapter(address(evil)));
        _crashTo1670();
        evil.setRate(address(0), address(usdc), 1670e18 / 1e12);
        evil.setRate(address(usdc), address(0), uint256(1e48) / 1670e18);
    }

    function _assertBooksMatchBalances() internal view {
        assertEq(sm.idleEth(), address(sm).balance, "idle ETH == balance");
        assertEq(sm.idleUsdc(), usdc.balanceOf(address(sm)), "idle USDC == balance");
    }

    function test_reentrancy_adapterDepositsThroughVault_reverts() public {
        evil.setReentry(smVault, abi.encodeWithSignature("deposit(uint256)", 500_000e6));
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _recentre();
        _assertBooksMatchBalances();
    }

    function test_reentrancy_adapterWithdrawsThroughVault_reverts() public {
        evil.setReentry(smVault, abi.encodeWithSignature("withdraw(uint256)", 1e6));
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _recentre();
        _assertBooksMatchBalances();
    }

    function test_reentrancy_adapterReentersRecentre_reverts() public {
        evil.setReentry(address(sm), abi.encodeCall(IStrategyManager.recentre, (_params())));
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _recentre();
        _assertBooksMatchBalances();
    }

    /// @notice Control: the same adapter with no re-entry completes, and the books match the balances.
    function test_reentrancy_controlWithoutReentry_succeeds() public {
        _recentre();
        assertGt(sm.activePosition().liquidity, 0);
        _assertBooksMatchBalances();
    }

    /// @notice Outside a keeper call the vault paths are unaffected by the lock.
    function test_reentrancy_vaultPathsWorkOutsideKeeperCalls() public {
        vm.startPrank(alice);
        usdc.approve(smVault, 1_000e6);
        ReentrantVaultStub(smVault).deposit(1_000e6);
        ReentrantVaultStub(smVault).withdraw(400e6);
        vm.stopPrank();
        _assertBooksMatchBalances();
    }
}
