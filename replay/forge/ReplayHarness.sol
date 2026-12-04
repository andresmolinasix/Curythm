// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm} from "forge-std/Vm.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {ProtocolFeeLibrary} from "@uniswap/v4-core/src/libraries/ProtocolFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Slot0, Slot0Library} from "@uniswap/v4-core/src/types/Slot0.sol";

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {CuratedHook} from "../../src/CuratedHook.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {RiskEngine} from "../../src/RiskEngine.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {HookConfig, LastMove, Position, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {MockLiquidityStrategy} from "../../test/mocks/MockLiquidityStrategy.sol";
import {Fixtures} from "../../test/utils/Fixtures.sol";
import {EventRef, SwapRow, UpdateRow} from "./ReplayTypes.sol";

/// @title ReplayHarness — Forge replay of H1 event chunks against the real hooked pool (H2)
/// @notice Deploys the real stack (PriceOracle A1, TimeWindowTrigger B1 or CompositeTrigger, RiskEngine C2,
///         CuratedHook D; MockLiquidityStrategy as the registered LP until lane E lands), then replays H1's ordered
///         events: `vm.roll`/`vm.warp` to each event's block and timestamp, oracle updates signed 2-of-3 with G1's
///         public test keys and pushed through `PriceOracle.update`, historical swaps executed through the v4 swap
///         router. Per swap it records the hook's classification (fee, multiplier, flagged, oracle age, reason), the
///         replayed output against history, and the post-swap price against history; per run a summary.
/// @dev Pool models (owner, H2):
///      - **anchored** (default): before each swap the pool's slot0 (sqrtPriceX96, tick) and active liquidity are set
///        to the historical pre-swap state, i.e. the previous historical swap's post-swap state, so the hook prices
///        historical flow at historical prices (what H4 reconciles against the Python backtest). The first swap of a
///        run only provides that state (warm-up, not executed, not recorded).
///      - **free-running**: the pool evolves with the replayed swaps from a full-range position holding the first
///        swap's historical liquidity; the deviation from history is recorded.
///      In both models the pool's protocol fee is set to the historical one (inferred per swap from the event fee
///      F = pf + lp − pf·lp/1e6 with lp = 3000), so an unflagged replayed swap pays exactly the historical total fee.
///      Swaps are exact-input of the amount the trader paid (the v4 Swap event doesn't say exact-in or exact-out); a
///      replayed output more than 1 bp from history on an unflagged swap hints at an exact-out swap in history.
///      Oracle updates go through a low-level call: a revert is counted as rejected (by error selector), and a
///      `false` return (A4, once it lands) as held. No ffi: the chunks are prepared by `replay/ci_replay.sh`.
abstract contract ReplayHarness is Fixtures {
    using StateLibrary for IPoolManager;
    using Slot0Library for Slot0;

    // ------------------------------------------------------------------ configuration
    /// @notice Replay settings. `exploratoryGapDeltaPips` only matters with `composite && gapOptIn`.
    struct ReplayConfig {
        string label; // run name (output folder); "-exploratory" is appended when the Gap rule is opted in
        bool anchored;
        bool composite;
        bool gapOptIn; // explicit opt-in to a non-pre-registered δ: the run is labelled exploratory
        int256 exploratoryGapDeltaPips;
        uint256 window; // W, seconds
        uint256 moveBps;
        uint256 kWad;
        uint256 latencyS; // keeper latency the events were exported with (recorded, not applied: H1 placed them)
    }

    /// @notice Counters of one run.
    struct Stats {
        uint256 events;
        uint256 updates;
        uint256 updatesAccepted;
        uint256 updatesRejected;
        uint256 updatesHeld;
        uint256 rejectedChangeTooLarge;
        uint256 swapsSeen;
        uint256 swapsWarmup;
        uint256 swapsSkipped; // zero or inconsistent amounts
        uint256 swapsFailed; // the router call reverted
        uint256 swapsReplayed;
        uint256 flagged;
        uint256 flaggedUp; // flagged ETH buys (after an up-move)
        uint256 flaggedDown; // flagged ETH sells (after a down-move)
        uint256 flaggedVolumeUsdc; // raw USDC (6 dec), historical USDC leg
        uint256 unflaggedVolumeUsdc;
        uint256 lpFeeUsdcFlagged; // USDC leg × LP fee pips / 1e6 (approximation of the LP fee in USDC terms)
        uint256 lpFeeUsdcUnflagged;
        uint256 outDiffOver1Bp;
        uint256 outDiffOver1BpUnflagged;
        uint256 unflaggedCompared;
        uint256 maxPriceDevBps; // |post-swap price − historical post-swap price|, bps of price
        uint256 protocolFeeUnresolved; // event fees no protocol fee reproduces
    }

    /// @dev Historical LP fee of the Base 0.30% pool (static PoolKey fee, no hook).
    uint24 internal constant HIST_LP_FEE = 3000;
    /// @dev Full-range ticks for tickSpacing 60.
    int24 internal constant FULL_RANGE_LOWER = -887_220;
    int24 internal constant FULL_RANGE_UPPER = 887_220;
    /// @dev Liquidity of the anchored model's reserve position (the swap math uses the anchored historical liquidity;
    ///      this position only funds payouts): ≈ 15.8k ETH and 63M USDC at $4,000.
    uint128 internal constant ANCHOR_RESERVE_LIQUIDITY = 1e18;
    /// @dev G1's public test keys (keepers/oracle_updater/fixtures.py VECTOR_KEYS). Never use on a real chain.
    uint256 internal constant KEY_A = 11;
    uint256 internal constant KEY_B = 22;
    uint256 internal constant KEY_C = 33;
    uint256 internal constant QUORUM = 2;

    bytes32 internal constant SWAP_CLASSIFIED_TOPIC = ICuratedHook.SwapClassified.selector;

    // ------------------------------------------------------------------ state
    ReplayConfig internal cfg;
    Stats internal stats;
    PriceOracle internal realOracle;
    IToxicityTrigger internal trigger;
    RiskEngine internal engine;
    CuratedHook internal curated;
    MockLiquidityStrategy internal strategy;
    address internal riskStrategy; // the address RiskEngine accepts setPosition from (stand-in for lane E)
    address internal trader;

    bool internal poolReady;
    uint160 internal anchorSqrtPrice; // historical post-swap state of the previous swap
    uint128 internal anchorLiquidity;

    string internal outDir;
    string internal resultsPath;
    uint256 internal startMs;

    // ------------------------------------------------------------------ defaults
    /// @notice ARCHITECTURE §12: TimeWindowTrigger (W 12 s, moveBps 5, k 2.0), anchored pool, latency 1 s.
    function defaultReplayConfig(string memory label) internal pure returns (ReplayConfig memory c) {
        c.label = label;
        c.anchored = true;
        c.window = 12;
        c.moveBps = 5;
        c.kWad = 2e18;
        c.latencyS = 1;
    }

    /// @notice The hook config of the replay: §12 values with the budget gas caps (12k / 11k / 73k). The one place
    ///         the hook's configuration is built (D5 repacks HookConfig; adapt here).
    function replayHookConfig() internal pure virtual returns (HookConfig memory) {
        return HookConfig({
            baseFee: 3000,
            minFee: 2400,
            maxFee: 6000,
            maxMultiplierWad: 2e18,
            oracleAlertAge: 330,
            maxOracleAge: 360,
            oracleGas: 12_000,
            triggerGas: 11_000,
            riskGas: 73_000,
            maxPoolOracleDeviationBps: 10
        });
    }

    // ------------------------------------------------------------------ deployment
    /// @notice Deploys the stack for `c`. The pool is initialized lazily at the first swap's historical price.
    function deployReplay(ReplayConfig memory c) internal virtual {
        if (c.composite && c.gapOptIn) c.label = string.concat(c.label, "-exploratory");
        cfg = c;
        deployManagerAndRouters();
        deployUsdc();
        _deployOracle();
        _deployTrigger(c);
        strategy = new MockLiquidityStrategy(manager);
        vm.deal(address(strategy), type(uint128).max);
        usdc.mint(address(strategy), type(uint128).max);
        riskStrategy = makeAddr("riskStrategy");
        engine = new RiskEngine(address(this), 0.5e18, replayHookConfig().oracleAlertAge);
        _deployHook();
        engine.bind(address(curated), riskStrategy, makeAddr("hedgeReporter"));
        trader = makeActor("trader");
    }

    function _deployOracle() internal {
        address[] memory signers = new address[](3);
        signers[0] = vm.addr(KEY_A);
        signers[1] = vm.addr(KEY_B);
        signers[2] = vm.addr(KEY_C);
        realOracle = new PriceOracle(address(this), signers, QUORUM);
        vm.label(address(realOracle), "PriceOracle");
    }

    function _deployTrigger(ReplayConfig memory c) internal {
        if (c.composite) {
            // Gap stays OFF unless explicitly opted in (no pre-registered δ is approved yet).
            CompositeTrigger ct = new CompositeTrigger(address(this), replayHookConfig().baseFee, 0);
            ct.setTimeWindowRule(true, c.window, c.moveBps, c.kWad);
            if (c.gapOptIn) ct.setGapRule(true, c.exploratoryGapDeltaPips, c.kWad);
            trigger = IToxicityTrigger(address(ct));
        } else {
            trigger = IToxicityTrigger(address(new TimeWindowTrigger(address(this), c.window, c.moveBps, c.kWad)));
        }
        vm.label(address(trigger), "Trigger");
    }

    /// @notice The one place the hook is built and wired (D5 rebase point).
    function _deployHook() internal virtual {
        curated = CuratedHook(
            deployV1Hook(
                abi.encodePacked(
                    type(CuratedHook).creationCode,
                    abi.encode(
                        manager,
                        address(this),
                        Currency.wrap(address(usdc)),
                        IPriceOracle(address(realOracle)),
                        trigger,
                        IRiskEngine(address(engine)),
                        replayHookConfig()
                    )
                )
            )
        );
        hook = curated;
        curated.registerStrategyManager(address(strategy));
    }

    /// @notice Initializes the pool at `sqrtPriceX96` and adds the full-range position (anchored: the reserve
    ///         position; free-running: `liquidity`), and tells RiskEngine about it.
    function _initPool(uint160 sqrtPriceX96, uint128 liquidity) internal {
        initEthUsdcPool(hook, sqrtPriceX96);
        uint128 l = cfg.anchored ? ANCHOR_RESERVE_LIQUIDITY : liquidity;
        strategy.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: FULL_RANGE_LOWER,
                tickUpper: FULL_RANGE_UPPER,
                liquidityDelta: int256(uint256(l)),
                salt: bytes32(0)
            })
        );
        vm.prank(riskStrategy);
        engine.setPosition(Position(FULL_RANGE_LOWER, FULL_RANGE_UPPER, l, bytes32(0)), 0);
        poolReady = true;
    }

    // ------------------------------------------------------------------ pool state (vm.store helper)
    /// @notice Storage slot of `_pools[id]` in the PoolManager (StateLibrary layout: mapping at slot 6).
    function poolStateSlot(PoolId id) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(PoolId.unwrap(id), StateLibrary.POOLS_SLOT));
    }

    /// @notice Writes the pool's sqrtPriceX96 (and the matching tick), protocol fee (both directions) and active
    ///         liquidity. The LP fee field is left as is. Read back through StateLibrary in the unit test.
    function setPoolState(uint160 sqrtPriceX96, uint24 protocolFee, uint128 liquidity) internal {
        bytes32 slot = poolStateSlot(poolId);
        Slot0 s0 = Slot0.wrap(vm.load(address(manager), slot));
        s0 = s0.setSqrtPriceX96(sqrtPriceX96)
            .setTick(TickMath.getTickAtSqrtPrice(sqrtPriceX96))
            .setProtocolFee(protocolFee);
        vm.store(address(manager), slot, Slot0.unwrap(s0));
        vm.store(address(manager), bytes32(uint256(slot) + StateLibrary.LIQUIDITY_OFFSET), bytes32(uint256(liquidity)));
    }

    /// @notice Writes only the protocol fee (free-running model).
    function setPoolProtocolFee(uint24 protocolFee) internal {
        bytes32 slot = poolStateSlot(poolId);
        Slot0 s0 = Slot0.wrap(vm.load(address(manager), slot)).setProtocolFee(protocolFee);
        vm.store(address(manager), slot, Slot0.unwrap(s0));
    }

    /// @notice The protocol fee pf (pips, same both directions, packed as v4 stores it) with
    ///         `pf + lp − pf·lp/1e6 == eventFee` for lp = 3000; `ok = false` if none does.
    function protocolFeeFor(uint256 eventFee) internal pure returns (uint24 packed, bool ok) {
        if (eventFee == HIST_LP_FEE) return (0, true);
        if (eventFee < HIST_LP_FEE) return (0, false);
        uint256 guess = (eventFee - HIST_LP_FEE) * 1e6 / (1e6 - HIST_LP_FEE);
        for (
            uint256 pf = guess > 2 ? guess - 2 : 0; pf <= guess + 2 && pf <= ProtocolFeeLibrary.MAX_PROTOCOL_FEE; ++pf) {
            if (pf + HIST_LP_FEE - pf * HIST_LP_FEE / 1e6 == eventFee) return (uint24(pf | (pf << 12)), true);
        }
        return (0, false);
    }

    // ------------------------------------------------------------------ oracle updates
    /// @notice The update signed by the two signers with the lowest addresses (quorum 2), sorted by signer address.
    function signUpdate(PriceUpdate memory u) internal view returns (bytes[] memory sigs) {
        bytes32 digest = realOracle.hashUpdate(u);
        uint256[3] memory keys = [KEY_A, KEY_B, KEY_C];
        // Sort keys by address (3 elements).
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

    function toPriceUpdate(UpdateRow memory r) internal pure returns (PriceUpdate memory u) {
        u.price = r.price;
        u.sqrtPriceX96 = r.sqrtPriceX96;
        u.timestamp = r.timestamp;
        u.lastMove = r.lastMove;
    }

    /// @notice Pushes one update; returns 0 accepted, 1 rejected (revert), 2 held (A4: `update` returned false).
    function pushUpdate(UpdateRow memory r) internal returns (uint256 outcome, bytes4 selector) {
        PriceUpdate memory u = toPriceUpdate(r);
        bytes[] memory sigs = signUpdate(u);
        (bool ok, bytes memory ret) = address(realOracle).call(abi.encodeCall(IPriceOracle.update, (u, sigs)));
        if (!ok) {
            if (ret.length >= 4) selector = bytes4(ret);
            return (1, selector);
        }
        if (ret.length == 32 && abi.decode(ret, (uint256)) == 0) return (2, bytes4(0));
        return (0, bytes4(0));
    }

    // ------------------------------------------------------------------ swaps
    /// @notice Direction and exact input of a historical swap: the trader paid the negative leg.
    function swapInput(SwapRow memory s) internal pure returns (bool ok, bool zeroForOne, uint256 amountIn) {
        if (s.amount0 < 0 && s.amount1 > 0) return (true, true, uint256(-s.amount0));
        if (s.amount1 < 0 && s.amount0 > 0) return (true, false, uint256(-s.amount1));
        return (false, false, 0);
    }

    /// @notice |a − b| × 1e4 / b > 1, i.e. more than 1 bp apart (b > 0).
    function differsOver1Bp(uint256 a, uint256 b) internal pure returns (bool) {
        uint256 d = a > b ? a - b : b - a;
        return d * 10_000 > b;
    }

    /// @notice |p − q| / q in bps of price, for sqrt prices (price ∝ sqrtP²).
    function priceDevBps(uint160 sqrtP, uint160 sqrtQ) internal pure returns (uint256) {
        uint256 p = uint256(sqrtP) * sqrtP >> 96;
        uint256 q = uint256(sqrtQ) * sqrtQ >> 96;
        uint256 d = p > q ? p - q : q - p;
        return q == 0 ? 0 : d * 10_000 / q;
    }

    // ------------------------------------------------------------------ the replay loop
    /// @notice Replays every `chunk-NNNNN.json` in `chunkDir` in order, writing results under replay/out/results/<label>/.
    function replayChunks(string memory chunkDir) internal {
        outDir = string.concat("replay/out/results/", cfg.label);
        vm.createDir(outDir, true);
        resultsPath = string.concat(outDir, "/results.jsonl");
        if (vm.exists(resultsPath)) vm.removeFile(resultsPath);
        startMs = vm.unixTime();
        uint256 k;
        while (true) {
            string memory path = string.concat(chunkDir, "/chunk-", _pad5(k), ".json");
            if (!vm.exists(path)) break;
            _replayChunk(vm.readFile(path));
            ++k;
        }
        require(k > 0, string.concat("ReplayHarness: no chunks in ", chunkDir, " (run replay/ci_replay.sh)"));
        _writeSummary(chunkDir, k);
    }

    function _replayChunk(string memory json) internal {
        EventRef[] memory order = abi.decode(vm.parseJson(json, ".events"), (EventRef[]));
        SwapRow[] memory swaps = abi.decode(vm.parseJson(json, ".swaps"), (SwapRow[]));
        UpdateRow[] memory updates = abi.decode(vm.parseJson(json, ".updates"), (UpdateRow[]));
        for (uint256 i; i < order.length; ++i) {
            EventRef memory e = order[i];
            vm.roll(e.blockNumber);
            vm.warp(e.ts);
            ++stats.events;
            if (e.kind == 0) _onUpdate(updates[e.index]);
            else _onSwap(swaps[e.index]);
        }
    }

    function _onUpdate(UpdateRow memory r) internal {
        ++stats.updates;
        (uint256 outcome, bytes4 sel) = pushUpdate(r);
        if (outcome == 0) {
            ++stats.updatesAccepted;
            return;
        }
        if (outcome == 2) ++stats.updatesHeld;
        else ++stats.updatesRejected;
        if (sel == IPriceOracle.PriceOracle__ChangeTooLarge.selector) ++stats.rejectedChangeTooLarge;
        vm.writeLine(
            resultsPath,
            string.concat(
                _header(),
                ',"kind":"oracleUpdate","block":',
                vm.toString(r.blockNumber),
                ',"timestamp":',
                vm.toString(r.timestamp),
                ',"outcome":"',
                outcome == 2 ? "held" : "rejected",
                '","selector":"',
                vm.toString(abi.encodePacked(sel)),
                '"}'
            )
        );
    }

    function _onSwap(SwapRow memory s) internal {
        ++stats.swapsSeen;
        (uint24 pf, bool pfOk) = protocolFeeFor(s.fee);
        if (!pfOk) ++stats.protocolFeeUnresolved;
        if (!poolReady) {
            _initPool(uint160(s.sqrtPriceX96), uint128(s.liquidity));
            anchorSqrtPrice = uint160(s.sqrtPriceX96);
            anchorLiquidity = uint128(s.liquidity);
            ++stats.swapsWarmup;
            return;
        }
        (bool ok, bool zeroForOne, uint256 amountIn) = swapInput(s);
        if (!ok) {
            ++stats.swapsSkipped;
            _setAnchor(s);
            return;
        }
        if (cfg.anchored) setPoolState(anchorSqrtPrice, pf, anchorLiquidity);
        else setPoolProtocolFee(pf);

        if (zeroForOne) vm.deal(trader, trader.balance + amountIn);
        else usdc.mint(trader, amountIn);

        vm.recordLogs();
        vm.prank(trader);
        try swapRouter.swap{value: zeroForOne ? amountIn : 0}(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) returns (
            BalanceDelta d
        ) {
            _record(s, zeroForOne, amountIn, d, pf, vm.getRecordedLogs());
        } catch {
            vm.getRecordedLogs();
            ++stats.swapsFailed;
        }
        _setAnchor(s);
    }

    function _setAnchor(SwapRow memory s) internal {
        anchorSqrtPrice = uint160(s.sqrtPriceX96);
        anchorLiquidity = uint128(s.liquidity);
    }

    /// @dev Classification fields of SwapClassified (data part; poolId is indexed).
    struct Classified {
        uint24 feePips;
        uint256 multiplierWad;
        bool flagged;
        uint256 oracleAge;
        uint8 reason;
        bool found;
    }

    function _classified(Vm.Log[] memory logs) internal view returns (Classified memory c) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(curated) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != SWAP_CLASSIFIED_TOPIC) continue;
            (,,, c.feePips, c.multiplierWad, c.flagged, c.oracleAge, c.reason) =
                abi.decode(logs[i].data, (bool, int128, int128, uint24, uint256, bool, uint256, uint8));
            c.found = true;
        }
    }

    function _record(
        SwapRow memory s,
        bool zeroForOne,
        uint256 amountIn,
        BalanceDelta d,
        uint24 pf,
        Vm.Log[] memory logs
    ) internal {
        ++stats.swapsReplayed;
        Classified memory c = _classified(logs);
        require(c.found, "ReplayHarness: no SwapClassified");
        int128 outReplay = zeroForOne ? d.amount1() : d.amount0();
        uint256 outR = outReplay > 0 ? uint256(int256(outReplay)) : 0;
        uint256 outH = uint256(zeroForOne ? s.amount1 : s.amount0);
        bool diff = differsOver1Bp(outR, outH);
        if (diff) ++stats.outDiffOver1Bp;
        uint256 usdcLeg = uint256(s.amount1 < 0 ? -s.amount1 : s.amount1);
        uint256 lpFeeUsdc = usdcLeg * c.feePips / 1e6;
        if (c.flagged) {
            ++stats.flagged;
            if (zeroForOne) ++stats.flaggedDown;
            else ++stats.flaggedUp;
            stats.flaggedVolumeUsdc += usdcLeg;
            stats.lpFeeUsdcFlagged += lpFeeUsdc;
        } else {
            ++stats.unflaggedCompared;
            if (diff) ++stats.outDiffOver1BpUnflagged;
            stats.unflaggedVolumeUsdc += usdcLeg;
            stats.lpFeeUsdcUnflagged += lpFeeUsdc;
        }
        (uint160 sqrtAfter,,,) = manager.getSlot0(poolId);
        uint256 dev = priceDevBps(sqrtAfter, uint160(s.sqrtPriceX96));
        if (dev > stats.maxPriceDevBps) stats.maxPriceDevBps = dev;
        _writeSwapLine(s, zeroForOne, amountIn, outR, outH, c, pf, sqrtAfter);
    }

    function _writeSwapLine(
        SwapRow memory s,
        bool zeroForOne,
        uint256 amountIn,
        uint256 outR,
        uint256 outH,
        Classified memory c,
        uint24 pf,
        uint160 sqrtAfter
    ) internal {
        string memory a = string.concat(
            _header(),
            ',"kind":"swap","block":',
            vm.toString(s.blockNumber),
            ',"logIndex":',
            vm.toString(s.logIndex),
            ',"ts":',
            vm.toString(s.ts),
            ',"zeroForOne":',
            zeroForOne ? "true" : "false",
            ',"amountIn":',
            vm.toString(amountIn),
            ',"outReplay":',
            vm.toString(outR),
            ',"outHist":',
            vm.toString(outH)
        );
        string memory b = string.concat(
            ',"feePips":',
            vm.toString(uint256(c.feePips)),
            ',"protocolFeePips":',
            vm.toString(uint256(pf & 0xfff)),
            ',"multiplierWad":',
            vm.toString(c.multiplierWad),
            ',"flagged":',
            c.flagged ? "true" : "false",
            ',"oracleAge":',
            vm.toString(c.oracleAge),
            ',"reason":',
            vm.toString(uint256(c.reason)),
            ',"sqrtPriceAfter":',
            vm.toString(uint256(sqrtAfter)),
            ',"sqrtPriceHist":',
            vm.toString(s.sqrtPriceX96),
            "}"
        );
        vm.writeLine(resultsPath, string.concat(a, b));
    }

    /// @notice Run header carried by every results line: run name, pool model, trigger, latency.
    function _header() internal view returns (string memory) {
        return string.concat(
            '{"run":"',
            cfg.label,
            '","model":"',
            cfg.anchored ? "anchored" : "free",
            '","trigger":"',
            cfg.composite ? "composite" : "timeWindow",
            '","exploratory":',
            (cfg.composite && cfg.gapOptIn) ? "true" : "false",
            ',"latencyS":',
            vm.toString(cfg.latencyS)
        );
    }

    function _writeSummary(string memory chunkDir, uint256 chunks) internal {
        string memory o = "summary";
        vm.serializeString(o, "run", cfg.label);
        vm.serializeString(o, "chunkDir", chunkDir);
        vm.serializeUint(o, "chunks", chunks);
        vm.serializeString(o, "model", cfg.anchored ? "anchored" : "free");
        vm.serializeString(o, "trigger", cfg.composite ? "composite" : "timeWindow");
        vm.serializeBool(o, "exploratory", cfg.composite && cfg.gapOptIn);
        vm.serializeInt(o, "gapDeltaPips", cfg.composite && cfg.gapOptIn ? cfg.exploratoryGapDeltaPips : int256(0));
        vm.serializeUint(o, "window", cfg.window);
        vm.serializeUint(o, "moveBps", cfg.moveBps);
        vm.serializeUint(o, "kWad", cfg.kWad);
        vm.serializeUint(o, "latencyS", cfg.latencyS);
        vm.serializeUint(o, "events", stats.events);
        vm.serializeUint(o, "updates", stats.updates);
        vm.serializeUint(o, "updatesAccepted", stats.updatesAccepted);
        vm.serializeUint(o, "updatesRejected", stats.updatesRejected);
        vm.serializeUint(o, "updatesHeld", stats.updatesHeld);
        vm.serializeUint(o, "rejectedChangeTooLarge", stats.rejectedChangeTooLarge);
        vm.serializeUint(o, "swapsSeen", stats.swapsSeen);
        vm.serializeUint(o, "swapsWarmup", stats.swapsWarmup);
        vm.serializeUint(o, "swapsSkipped", stats.swapsSkipped);
        vm.serializeUint(o, "swapsFailed", stats.swapsFailed);
        vm.serializeUint(o, "swapsReplayed", stats.swapsReplayed);
        vm.serializeUint(o, "flagged", stats.flagged);
        vm.serializeUint(o, "flaggedUp", stats.flaggedUp);
        vm.serializeUint(o, "flaggedDown", stats.flaggedDown);
        vm.serializeUint(o, "flaggedVolumeUsdc", stats.flaggedVolumeUsdc);
        vm.serializeUint(o, "unflaggedVolumeUsdc", stats.unflaggedVolumeUsdc);
        vm.serializeUint(o, "lpFeeUsdcFlagged", stats.lpFeeUsdcFlagged);
        vm.serializeUint(o, "lpFeeUsdcUnflagged", stats.lpFeeUsdcUnflagged);
        vm.serializeUint(o, "outDiffOver1Bp", stats.outDiffOver1Bp);
        vm.serializeUint(o, "outDiffOver1BpUnflagged", stats.outDiffOver1BpUnflagged);
        vm.serializeUint(o, "unflaggedCompared", stats.unflaggedCompared);
        vm.serializeUint(o, "maxPriceDevBps", stats.maxPriceDevBps);
        vm.serializeUint(o, "protocolFeeUnresolved", stats.protocolFeeUnresolved);
        string memory j = vm.serializeUint(o, "wallMs", vm.unixTime() - startMs);
        vm.writeJson(j, string.concat(outDir, "/summary.json"));
    }

    function _pad5(uint256 k) internal pure returns (string memory) {
        bytes memory b = new bytes(5);
        for (uint256 i; i < 5; ++i) {
            b[4 - i] = bytes1(uint8(48 + k % 10));
            k /= 10;
        }
        return string(b);
    }
}
