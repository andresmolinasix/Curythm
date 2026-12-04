// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {CuratedVault} from "../../src/CuratedVault.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {RiskEngine} from "../../src/RiskEngine.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {
    HedgeIntent,
    HedgeReport,
    HookConfig,
    LastMove,
    NavBreakdown,
    PriceUpdate,
    RECENTRE_METHOD_A,
    RangeConfig,
    RecentreParams,
    RiskState
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {MockHedgeReporter} from "../mocks/MockHedgeReporter.sol";
import {MockSwapAdapter} from "../mocks/MockSwapAdapter.sol";
import {Fixtures} from "../utils/Fixtures.sol";
import {GasBudget} from "../utils/GasBudget.sol";
import {StrategyManagerHarness} from "../utils/StrategyManagerHarness.sol";

/// @title Lifecycle — DEMO end-to-end walk through one deposit-to-withdrawal cycle (demo/lifecycle branch only)
/// @notice Real contracts: PriceOracle (2-of-3 signed updates), TimeWindowTrigger, CuratedHook (D5), RiskEngine,
///         StrategyManager (E1 + E2-lite deployIdle / shouldRecentre / recentre), CuratedVault (vault-lite, ERC-4626),
///         the v4 PoolManager. Simulated: the hedge venue and its reporter (MockHedgeReporter), the external swap venue
///         (MockSwapAdapter at the oracle price minus 5 bps) and, until A4 lands, PriceOracle.heldSince() (mocked: 0).
///         Run: `forge test --match-path test/e2e/Lifecycle.t.sol -vv`.
contract LifecycleTest is Fixtures {
    using StateLibrary for IPoolManager;

    uint256 internal constant KEY_A = 11;
    uint256 internal constant KEY_B = 22;
    uint256 internal constant KEY_C = 33;
    uint256 internal constant QUORUM = 2;

    uint256 internal constant DEPOSIT = 10_000e6;
    uint256 internal constant BUFFER_BPS = 1500;
    uint256 internal constant SWAP_COST_BPS = 5;

    PriceOracle internal realOracle;
    TimeWindowTrigger internal trigger;
    RiskEngine internal engine;
    CuratedHook internal curated;
    StrategyManagerHarness internal sm;
    MockHedgeReporter internal reporter;
    CuratedVault internal vault;
    MockSwapAdapter internal adapter;

    address internal depositor;
    address internal trader;

    // ================================================================== setup

    function setUp() public {
        vm.warp(1_790_000_000);
        deployManagerAndRouters();
        deployUsdc();

        address[] memory signers = new address[](3);
        signers[0] = vm.addr(KEY_A);
        signers[1] = vm.addr(KEY_B);
        signers[2] = vm.addr(KEY_C);
        realOracle = new PriceOracle(address(this), signers, QUORUM);
        vm.label(address(realOracle), "PriceOracle");

        trigger = new TimeWindowTrigger(address(this), 12, 5, 2e18); // W 12 s, move > 5 bps, k 2.0
        vm.label(address(trigger), "TimeWindowTrigger");

        HookConfig memory hc = demoHookConfig();
        engine = new RiskEngine(address(this), 0.5e18, hc.oracleAlertAge);
        vm.label(address(engine), "RiskEngine");

        curated = CuratedHook(
            deployV1Hook(
                abi.encodePacked(
                    type(CuratedHook).creationCode,
                    abi.encode(
                        manager,
                        address(this),
                        Currency.wrap(address(usdc)),
                        IPriceOracle(address(realOracle)),
                        IToxicityTrigger(address(trigger)),
                        IRiskEngine(address(engine)),
                        hc
                    )
                )
            )
        );
        hook = curated;

        sm = new StrategyManagerHarness(
            manager, ICuratedHook(address(curated)), IERC20(address(usdc)), address(this), demoRangeConfig()
        );
        vm.label(address(sm), "StrategyManager");
        reporter = new MockHedgeReporter();
        reporter.setRiskEngine(IRiskEngine(address(engine)));
        vm.label(address(reporter), "HedgeReporter(mock)");

        engine.bind(address(curated), address(sm), address(reporter));
        curated.registerStrategyManager(address(sm));
        initEthUsdcPool(hook, TickMath.getSqrtPriceAtTick(START_TICK));
        vault = new CuratedVault(IERC20(address(usdc)), IStrategyManager(address(sm)), address(this));
        vm.label(address(vault), "CuratedVault");
        sm.bindVault(address(vault));
        adapter = new MockSwapAdapter();
        vm.label(address(adapter), "SwapAdapter(mock venue)");
        vm.deal(address(adapter), 100_000 ether);
        usdc.mint(address(adapter), 1_000_000_000e6);
        sm.setSwapAdapter(ISwapAdapter(address(adapter)));
        keeper = makeAddr("rangeKeeper");
        sm.grantRole(Roles.KEEPER_ROLE, keeper);
        // DEMO STAND-IN until A4 lands: the real PriceOracle has no heldSince() yet; nothing is held.
        vm.mockCall(address(realOracle), abi.encodeWithSignature("heldSince()"), abi.encode(uint256(0)));

        depositor = makeActor("depositor");
        trader = makeActor("trader");

        // First signed price at the pool price, no move recorded.
        pushOracle(poolSqrtPrice(), LastMove(0, 0, 0));
        setAdapterRates();
    }

    function demoHookConfig() internal pure returns (HookConfig memory) {
        return HookConfig({
            baseFee: 3000,
            minFee: 2400,
            maxFee: 6000,
            maxMultiplierWad: 2e18,
            oracleAlertAge: 330,
            maxOracleAge: 360,
            oracleGas: GasBudget.ORACLE_CAP,
            triggerGas: GasBudget.TRIGGER_CAP,
            riskGas: GasBudget.RISK_CAP,
            maxPoolOracleDeviationBps: 10
        });
    }

    function demoRangeConfig() internal pure returns (RangeConfig memory) {
        return RangeConfig({
            widthBelowBps: 460,
            widthAboveBps: 430,
            edgeBufferBps: 50,
            edgeDwell: 300,
            method: RECENTRE_METHOD_A,
            maxSlippageBps: 50,
            maxPoolOracleDeviationBps: 100
        });
    }

    // ================================================================== the cycle

    function test_lifecycle() public {
        console2.log("=== Curated Liquidity Hook: one full life cycle (demo) ===");
        console2.log("");

        // ---------------------------------------------------------- 1. deposit
        console2.log("STEP 1  Deposit 10,000 USDC -> shares   [REAL CuratedVault, ERC-4626]");
        vm.startPrank(depositor);
        usdc.approve(address(vault), DEPOSIT);
        uint256 shares = vault.deposit(DEPOSIT, depositor);
        vm.stopPrank();
        console2.log("  depositor shares (cvUSDC, 12 dec)", shares);
        logUsd("  vault NAV (totalAssets)      ", vault.totalAssets());
        logUsd("  strategy idle USDC           ", sm.idleUsdc());
        assertEq(sm.idleUsdc(), DEPOSIT);
        console2.log("");

        // ---------------------------------------------------------- 2. add liquidity, keep 15% buffer
        console2.log("STEP 2  Keeper deploys idle USDC in range, keeps a 15% buffer   [REAL deployIdle; venue MOCK]");
        vm.prank(keeper);
        sm.deployIdle(params());
        (int24 lo, int24 hi) = (sm.activePosition().tickLower, sm.activePosition().tickUpper);
        console2.log("  range ticks                  ", vm.toString(lo), "..", vm.toString(hi));
        console2.log("  pool tick                    ", vm.toString(currentTick()));
        console2.log("  liquidity                    ", uint256(sm.activePosition().liquidity));
        logUsd("  buffer kept idle (USDC)      ", sm.idleUsdc());
        logUsd("  NAV after deploy             ", sm.totalNav());
        assertGt(sm.activePosition().liquidity, 0);
        assertTrue(currentTick() > lo && currentTick() < hi);
        assertApproxEqRel(sm.idleUsdc(), sm.totalNav() * BUFFER_BPS / 10_000, 0.02e18);
        assertGt(engine.deltaBookAt(poolSqrtPrice()), 0, "RiskEngine saw the position");
        console2.log("  RiskEngine book delta (mETH)  ", uint256(engine.deltaBookAt(poolSqrtPrice())) / 1e15);
        console2.log("");

        // ---------------------------------------------------------- 3. signed oracle update +7 bps
        console2.log("STEP 3  Signed oracle update (2 of 3 signers) records a +7 bps move   [REAL PriceOracle]");
        nextBlock(1);
        uint256 p0 = realOracle.read().price;
        uint256 p1 = p0 * 10_007 / 10_000;
        pushOracle(priceToSqrtPriceX96(p1), LastMove(block.timestamp, 1, 7));
        console2.log("  oracle price before (USDC/ETH)", p0 / 1e18);
        console2.log("  oracle price after  (USDC/ETH)", realOracle.read().price / 1e18);
        assertEq(realOracle.read().lastMove.direction, 1);
        assertEq(realOracle.read().lastMove.sizeBps, 7);
        console2.log("");

        // ---------------------------------------------------------- 4. surcharge vs base fee
        console2.log("STEP 4  Same-direction swap pays 0.60%, opposite swap pays 0.30%   [REAL trigger + hook]");
        nextBlock(1);
        vm.recordLogs();
        swap(trader, false, -int256(2_000e6)); // buys ETH right after an up-move: toxic flow
        (uint24 feeWith, bool flaggedWith) = lastClassification();
        nextBlock(1);
        swap(trader, true, -int256(0.5 ether)); // sells ETH: against the move
        (uint24 feeAgainst, bool flaggedAgainst) = lastClassification();
        console2.log("  buy ETH 2,000 USDC  fee pips ", uint256(feeWith), flaggedWith ? "(surcharged)" : "");
        console2.log("  sell 0.5 ETH        fee pips ", uint256(feeAgainst), flaggedAgainst ? "(surcharged)" : "");
        assertEq(feeWith, 6000);
        assertTrue(flaggedWith);
        assertEq(feeAgainst, 3000);
        assertFalse(flaggedAgainst);
        console2.log("");

        // ---------------------------------------------------------- 5. accounting + hedge intent
        console2.log("STEP 5  afterSwap accounting in RiskEngine + HedgeIntentRaised   [REAL RiskEngine]");
        RiskState memory rs = engine.riskState();
        console2.log("  swaps / flagged              ", rs.swapCount, rs.flaggedSwapCount);
        logUsd("  LP fees on flagged swaps     ", rs.flaggedFeesUsdc);
        logUsd("  LP fees on normal swaps      ", rs.unflaggedFeesUsdc);
        (bool raised, HedgeIntent memory intent) = lastHedgeIntent();
        assertTrue(raised, "HedgeIntentRaised");
        console2.log("  hedge intent: book delta (mETH)", uint256(intent.deltaBook) / 1e15);
        console2.log("  hedge intent: band (mETH)      ", intent.band / 1e15);
        assertEq(rs.swapCount, 2);
        assertEq(rs.flaggedSwapCount, 1);
        console2.log("");

        // ---------------------------------------------------------- 6. hedge keeper fills
        console2.log("STEP 6  Hedge keeper shorts the gap; reporter records the position   [venue + reporter: MOCK]");
        int256 shortEth = -intent.gap;
        reporter.report(
            HedgeReport({
                position: shortEth,
                equityUsdc: 500e6,
                marginBalanceUsdc: 500e6,
                fundingPaidUsdc: 0,
                cumulativeDepositsUsdc: 500e6,
                cumulativeWithdrawalsUsdc: 0,
                timestamp: block.timestamp,
                nonce: 1
            }),
            ""
        );
        rs = engine.riskState();
        console2.log("  perp position (mETH, short)  ", uint256(-rs.hedgePosition) / 1e15);
        assertEq(rs.hedgePosition, shortEth);
        nextBlock(1);
        vm.recordLogs();
        swap(trader, true, -int256(0.01 ether));
        lastClassification();
        (raised,) = lastHedgeIntent();
        console2.log("  next swap raises a new intent?", raised ? "yes" : "no (gap inside band)");
        assertFalse(raised);
        console2.log("");

        // ---------------------------------------------------------- 7. price leaves the range -> re-centre
        console2.log(
            "STEP 7  Price leaves the range -> keeper re-centres   [REAL shouldRecentre + recentre; venue MOCK]"
        );
        nextBlock(100); // the oracle's change bound recovers 5 bps/s: 150 + 500 bps allowed
        vm.recordLogs();
        swap(trader, false, -int256(1_000_000e6), TickMath.getSqrtPriceAtTick(hi + 60), "");
        bool left = sawOutOfRange();
        console2.log("  pool tick now                ", vm.toString(currentTick()));
        console2.log("  hook emitted OutOfRange      ", left ? "yes" : "no");
        assertTrue(left);
        pushOracle(poolSqrtPrice(), LastMove(block.timestamp, 1, 500));
        setAdapterRates();
        console2.log("  oracle follows (USDC/ETH)    ", realOracle.read().price / 1e18);
        (bool needed, uint8 reason) = sm.shouldRecentre();
        console2.log("  shouldRecentre               ", needed ? "yes" : "no", reason);
        assertTrue(needed);
        uint256 navBefore = sm.totalNav();
        vm.prank(keeper);
        sm.recentre(params());
        (lo, hi) = (sm.activePosition().tickLower, sm.activePosition().tickUpper);
        console2.log("  new range ticks              ", vm.toString(lo), "..", vm.toString(hi));
        logUsd("  NAV before re-centre         ", navBefore);
        logUsd("  NAV after re-centre          ", sm.totalNav());
        assertTrue(currentTick() > lo && currentTick() < hi);
        (needed,) = sm.shouldRecentre();
        assertFalse(needed);
        console2.log("");

        // ---------------------------------------------------------- 8. withdraw
        console2.log("STEP 8  Withdraw from the buffer; NAV includes fees + surcharges; hedge shown alongside");
        NavBreakdown memory n = sm.nav();
        logUsd("  NAV: position                ", n.positionValue);
        logUsd("  NAV: idle USDC (buffer)      ", n.idleUsdc);
        logUsd("  NAV: idle ETH                ", n.idleEthValue);
        logUsd("  NAV total                    ", n.total);
        rs = engine.riskState();
        logUsd("  LP fees earned (base + surcharge)", rs.flaggedFeesUsdc + rs.unflaggedFeesUsdc);
        console2.log("  hedge equity (NOT in NAV)    ", uint256(reporter.latest().equityUsdc) / 1e6, "USDC");
        uint256 redeem = vault.balanceOf(depositor) / 10;
        uint256 before = usdc.balanceOf(depositor);
        vm.prank(depositor);
        uint256 assets = vault.redeem(redeem, depositor, depositor);
        logUsd("  redeemed 10% of shares for   ", usdc.balanceOf(depositor) - before);
        logUsd("  depositor position left      ", vault.convertToAssets(vault.balanceOf(depositor)));
        assertEq(usdc.balanceOf(depositor) - before, assets);
        assertGt(assets, 0);
        console2.log("");
        console2.log("=== cycle complete ===");
    }

    // ================================================================== helpers

    function params() internal view returns (RecentreParams memory) {
        return RecentreParams({minAmountOut: 0, swapData: "", deadline: block.timestamp + 60});
    }

    /// @notice The mock venue quotes the oracle price minus SWAP_COST_BPS both ways.
    function setAdapterRates() internal {
        uint256 priceWad = realOracle.read().price;
        adapter.setRate(address(0), address(usdc), priceWad * (10_000 - SWAP_COST_BPS) / 10_000 / 1e12);
        adapter.setRate(address(usdc), address(0), Math.mulDiv(1e48, 10_000 - SWAP_COST_BPS, priceWad * 10_000));
    }

    function pushOracle(uint160 sqrtPriceX96, LastMove memory m) internal {
        PriceUpdate memory u = PriceUpdate({
            price: LPMath.priceWadFromSqrtPriceX96(sqrtPriceX96),
            sqrtPriceX96: sqrtPriceX96,
            timestamp: block.timestamp,
            lastMove: m
        });
        realOracle.update(u, signUpdate(u));
    }

    function signUpdate(PriceUpdate memory u) internal view returns (bytes[] memory sigs) {
        bytes32 digest = realOracle.hashUpdate(u);
        uint256[3] memory keys = [KEY_A, KEY_B, KEY_C];
        for (uint256 i; i < 3; ++i) {
            for (uint256 j = i + 1; j < 3; ++j) {
                if (vm.addr(keys[j]) < vm.addr(keys[i])) (keys[i], keys[j]) = (keys[j], keys[i]);
            }
        }
        sigs = new bytes[](QUORUM);
        for (uint256 i; i < QUORUM; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }
    }

    function poolSqrtPrice() internal view returns (uint160 sp) {
        (sp,,,) = manager.getSlot0(poolId);
    }

    function currentTick() internal view returns (int24 t) {
        (, t,,) = manager.getSlot0(poolId);
    }

    bool internal intentSeen;
    HedgeIntent internal seenIntent;

    /// @notice Fee and flag of the most recent SwapClassified in the logs recorded since the last read; also
    ///         remembers the last HedgeIntentRaised in the same logs (vm.getRecordedLogs drains the buffer).
    function lastClassification() internal returns (uint24 feePips, bool flagged) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        intentSeen = false;
        for (uint256 i; i < logs.length; ++i) {
            bytes32 t0 = logs[i].topics[0];
            if (t0 == ICuratedHook.SwapClassified.selector) {
                (,,, feePips,, flagged,,) =
                    abi.decode(logs[i].data, (bool, int128, int128, uint24, uint256, bool, uint256, uint8));
                found = true;
            } else if (t0 == ICuratedEvents.HedgeIntentRaised.selector) {
                intentSeen = true;
                seenIntent = abi.decode(logs[i].data, (HedgeIntent));
            }
        }
        require(found, "no SwapClassified");
    }

    /// @notice The HedgeIntentRaised seen by the last `lastClassification` read.
    function lastHedgeIntent() internal view returns (bool, HedgeIntent memory) {
        return (intentSeen, seenIntent);
    }

    function sawOutOfRange() internal returns (bool) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == ICuratedHook.OutOfRange.selector) return true;
        }
        return false;
    }

    function logUsd(string memory label, uint256 raw6) internal pure {
        console2.log(label, string.concat(vm.toString(raw6 / 1e6), ".", pad2((raw6 % 1e6) / 1e4), " USDC"));
    }

    function pad2(uint256 x) internal pure returns (string memory) {
        return x < 10 ? string.concat("0", vm.toString(x)) : vm.toString(x);
    }
}
