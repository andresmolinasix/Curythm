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
    RiskState
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../../src/interfaces/ICuratedEvents.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

import {MockHedgeReporter} from "../mocks/MockHedgeReporter.sol";
import {Fixtures} from "../utils/Fixtures.sol";
import {GasBudget} from "../utils/GasBudget.sol";
import {StrategyManagerHarness} from "../utils/StrategyManagerHarness.sol";

/// @title Lifecycle — DEMO end-to-end walk through one deposit-to-withdrawal cycle (demo/lifecycle branch only)
/// @notice Real contracts: PriceOracle (2-of-3 signed updates), TimeWindowTrigger, CuratedHook (D5), RiskEngine,
///         StrategyManager (E1), the v4 PoolManager. Simulated: the hedge venue and its reporter (MockHedgeReporter),
///         and — until the lane demo commits land — the vault (this test stands in: 1 share = 1 USDC at deposit),
///         the split / re-centre swap (a "swap desk" at the oracle price) and the re-centre decision (E2).
///         Run: `forge test --match-path test/e2e/Lifecycle.t.sol -vv`.
contract LifecycleTest is Fixtures {
    using StateLibrary for IPoolManager;

    uint256 internal constant KEY_A = 11;
    uint256 internal constant KEY_B = 22;
    uint256 internal constant KEY_C = 33;
    uint256 internal constant QUORUM = 2;

    uint256 internal constant DEPOSIT = 10_000e6;
    uint256 internal constant BUFFER_BPS = 1500;
    int24 internal constant HALF_BELOW = 480; // ≈ −4.7 %
    int24 internal constant HALF_ABOVE = 420; // ≈ +4.3 %

    PriceOracle internal realOracle;
    TimeWindowTrigger internal trigger;
    RiskEngine internal engine;
    CuratedHook internal curated;
    StrategyManagerHarness internal sm;
    MockHedgeReporter internal reporter;

    address internal depositor;
    address internal trader;
    uint256 internal shares; // stand-in vault ledger
    uint256 internal totalShares;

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
        sm.bindVault(address(this)); // DEMO: this test is the vault until vault-lite lands
        // DEMO STAND-IN until A4 lands: the real PriceOracle has no heldSince() yet; nothing is held.
        vm.mockCall(address(realOracle), abi.encodeWithSignature("heldSince()"), abi.encode(uint256(0)));

        depositor = makeActor("depositor");
        trader = makeActor("trader");

        // First signed price at the pool price, no move recorded.
        pushOracle(poolSqrtPrice(), LastMove(0, 0, 0));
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
        console2.log("STEP 1  Deposit 10,000 USDC -> shares   [vault: STAND-IN until vault-lite]");
        vm.prank(depositor);
        usdc.transfer(address(sm), DEPOSIT);
        sm.onDeposit(DEPOSIT);
        shares = DEPOSIT; // 1 share = 1 USDC at the first deposit
        totalShares = shares;
        logUsd("  depositor shares             ", shares);
        logUsd("  strategy idle USDC           ", sm.idleUsdc());
        assertEq(sm.idleUsdc(), DEPOSIT);
        console2.log("");

        // ---------------------------------------------------------- 2. add liquidity, keep 15% buffer
        console2.log("STEP 2  Strategy adds liquidity in range, keeps a 15% buffer   [split swap: SIMULATED desk]");
        uint256 buffer = DEPOSIT * BUFFER_BPS / 10_000;
        (int24 lo, int24 hi) = centredRange(currentTick());
        uint128 liq = deployCapital(lo, hi, DEPOSIT - buffer);
        console2.log("  range ticks                  ", vm.toString(lo), "..", vm.toString(hi));
        console2.log("  liquidity                    ", uint256(liq));
        logUsd("  buffer kept idle (USDC)      ", sm.idleUsdc());
        assertEq(sm.activePosition().liquidity, liq);
        assertApproxEqAbs(sm.idleUsdc(), buffer, 10e6); // 0.1% sizing margin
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
        console2.log("STEP 7  Price leaves the range -> re-centre   [decision + swap: STAND-IN until E2-lite]");
        nextBlock(80); // the oracle's change bound recovers 5 bps/s: 150 + 400 bps allowed
        vm.recordLogs();
        swap(trader, false, -int256(1_000_000e6), TickMath.getSqrtPriceAtTick(hi + 120), "");
        bool left = sawOutOfRange();
        console2.log("  pool tick now                ", vm.toString(currentTick()));
        console2.log("  hook emitted OutOfRange      ", left ? "yes" : "no");
        assertTrue(left);
        pushOracle(poolSqrtPrice(), LastMove(block.timestamp, 1, 500));
        console2.log("  oracle follows (USDC/ETH)    ", realOracle.read().price / 1e18);

        uint256 navBefore = navNow().total;
        sm.exposed_removeLiquidity(sm.activePosition().liquidity);
        uint256 capital = navNow().total - DEPOSIT * BUFFER_BPS / 10_000;
        (lo, hi) = centredRange(currentTick());
        liq = deployCapital(lo, hi, capital > sm.idleUsdc() ? sm.idleUsdc() : capital);
        console2.log("  new range ticks              ", vm.toString(lo), "..", vm.toString(hi));
        logUsd("  NAV before / after re-centre ", navBefore);
        logUsd("                               ", navNow().total);
        assertTrue(currentTick() > lo && currentTick() < hi);
        console2.log("");

        // ---------------------------------------------------------- 8. withdraw
        console2.log("STEP 8  Withdraw from the buffer; NAV includes fees + surcharges; hedge shown alongside");
        NavBreakdown memory n = navNow();
        logUsd("  NAV: position                ", n.positionValue);
        logUsd("  NAV: idle USDC (buffer)      ", n.idleUsdc);
        logUsd("  NAV: idle ETH                ", n.idleEthValue);
        logUsd("  NAV total                    ", n.total);
        rs = engine.riskState();
        logUsd("  of which fees earned (all)   ", rs.flaggedFeesUsdc + rs.unflaggedFeesUsdc);
        console2.log("  hedge equity (NOT in NAV)    ", uint256(reporter.latest().equityUsdc) / 1e6, "USDC");
        uint256 redeem = 1_000e6;
        uint256 assets = Math.mulDiv(redeem, n.total, totalShares);
        uint256 before = usdc.balanceOf(depositor);
        sm.payWithdrawal(depositor, assets);
        shares -= redeem;
        totalShares -= redeem;
        logUsd("  redeemed 1,000 shares for    ", usdc.balanceOf(depositor) - before);
        logUsd("  depositor shares left        ", shares);
        assertEq(usdc.balanceOf(depositor) - before, assets);
        console2.log("");
        console2.log("=== cycle complete ===");
    }

    // ================================================================== helpers

    /// @notice A range of HALF_BELOW / HALF_ABOVE ticks around `tick`, on the tick spacing.
    function centredRange(int24 tick) internal pure returns (int24 lo, int24 hi) {
        int24 t = tick / TICK_SPACING * TICK_SPACING;
        if (tick < 0 && tick % TICK_SPACING != 0) t -= TICK_SPACING;
        lo = t - HALF_BELOW;
        hi = t + HALF_ABOVE;
    }

    /// @notice DEMO stand-in for E2 `deployIdle`: swap the ETH share at the oracle price with a desk, then add.
    function deployCapital(int24 lo, int24 hi, uint256 capitalUsdc) internal returns (uint128 liq) {
        uint160 sp = poolSqrtPrice();
        uint256 price = realOracle.read().price;
        (uint256 a0, uint256 a1) = LPMath.amountsRaw(sp, lo, hi, 1e15);
        uint256 unitValue = Math.mulDiv(a0, price, 1e30) + a1;
        uint256 l = Math.mulDiv(capitalUsdc, 1e15, unitValue) * 999 / 1000;
        uint256 ethNeeded = Math.mulDiv(a0, l, 1e15, Math.Rounding.Ceil) + 1e9; // + dust for v4 rounding
        uint256 ethHave = sm.idleEth();
        if (ethNeeded > ethHave) {
            uint256 eth = ethNeeded - ethHave;
            uint256 usdcOut = Math.mulDiv(eth, price, 1e30, Math.Rounding.Ceil);
            address desk = makeAddr("swapDesk");
            sm.payWithdrawal(desk, usdcOut); // USDC leaves the strategy...
            vm.deal(address(this), address(this).balance + eth);
            sm.exposed_fundEth{value: eth}(); // ...ETH comes back at the oracle price
        }
        liq = uint128(l);
        sm.exposed_addLiquidity(lo, hi, liq);
    }

    function navNow() internal view returns (NavBreakdown memory) {
        // DEMO: E1's valuation at the oracle price; the stale/held guard needs A4's heldSince on PriceOracle.
        return sm.exposed_navAt(realOracle.read().price, uint160(realOracle.read().sqrtPriceX96));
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
