// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

import {LastMove, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

import {ReplayHarness} from "./ReplayHarness.sol";
import {EventRef, SwapRow, UpdateRow} from "./ReplayTypes.sol";

/// @notice Unit tests of the harness pieces; no chunk files needed.
contract ReplayHarnessUnitTest is ReplayHarness {
    using StateLibrary for IPoolManager;

    uint160 internal constant SQRT_4000 = 5_010_828_967_500_958_623_728_276; // ≈ $4,000 (raw units)
    uint256 internal constant T0 = 1_795_240_801;

    function setUp() public {
        deployReplay(defaultReplayConfig("unit"));
        vm.warp(T0);
    }

    // ------------------------------------------------------------------ pool state helper
    function test_setPoolState_readsBackThroughStateLibrary() public {
        _initPool(SQRT_4000, 1e15);
        (,,, uint24 lpFeeBefore) = manager.getSlot0(poolId);
        uint160 target = SQRT_4000 + 12_345_678_901_234_567;
        (uint24 pf,) = protocolFeeFor(3499);
        setPoolState(target, pf, 987_654_321_000);
        (uint160 sqrtP, int24 tick, uint24 protocolFee, uint24 lpFee) = manager.getSlot0(poolId);
        assertEq(sqrtP, target);
        assertEq(tick, TickMath.getTickAtSqrtPrice(target));
        assertEq(protocolFee, pf);
        assertEq(lpFee, lpFeeBefore, "LP fee field untouched");
        assertEq(manager.getLiquidity(poolId), 987_654_321_000);
        setPoolProtocolFee(0);
        (sqrtP,, protocolFee,) = manager.getSlot0(poolId);
        assertEq(protocolFee, 0);
        assertEq(sqrtP, target, "protocol-fee write keeps the price");
    }

    function testFuzz_setPoolState_roundTrip(uint160 sqrtP, uint16 pf, uint128 liquidity) public {
        _initPool(SQRT_4000, 1e15);
        sqrtP = uint160(bound(sqrtP, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        pf = uint16(bound(pf, 0, 1000));
        uint24 packed = uint24(pf) | (uint24(pf) << 12);
        setPoolState(sqrtP, packed, liquidity);
        (uint160 s, int24 t, uint24 p,) = manager.getSlot0(poolId);
        assertEq(s, sqrtP);
        assertEq(t, TickMath.getTickAtSqrtPrice(sqrtP));
        assertEq(p, packed);
        assertEq(manager.getLiquidity(poolId), liquidity);
    }

    function test_protocolFeeFor() public pure {
        (uint24 p, bool ok) = protocolFeeFor(3000);
        assertTrue(ok);
        assertEq(p, 0);
        (p, ok) = protocolFeeFor(3499); // Base 0.30% since 2026-07-27: pf = 500
        assertTrue(ok);
        assertEq(p & 0xfff, 500);
        assertEq(p >> 12, 500);
        (, ok) = protocolFeeFor(2999);
        assertFalse(ok);
    }

    function testFuzz_protocolFeeFor_inverts(uint16 pf) public pure {
        pf = uint16(bound(pf, 0, 1000));
        uint256 f = uint256(pf) + 3000 - uint256(pf) * 3000 / 1e6;
        (uint24 p, bool ok) = protocolFeeFor(f);
        assertTrue(ok);
        uint256 got = p & 0xfff;
        assertEq(got + 3000 - got * 3000 / 1e6, f);
    }

    // ------------------------------------------------------------------ chunk decoding
    function test_decode_handWrittenChunk() public pure {
        string memory json = string.concat(
            '{"events":[{"block":60255961,"index":0,"kind":0,"ts":1795240801},',
            '{"block":60255962,"index":0,"kind":1,"ts":1795240802}],',
            '"swaps":[{"amount0":-1000000000000000000,"amount1":3995120000,"block":60255962,"fee":3499,',
            '"liquidity":1148005688801515171,"logIndex":7,"sender":"0x0000000000e6a41ae0e9b9369378dedc44b46022",',
            '"sqrtPriceX96":5010828967500958623728276,"tick":-195512,"ts":1795240802,',
            '"txHash":"0x3d59fc1c8ced6b0bfddf26785acf7a0e51fb93b607c4ad49ff76319487ddfbe2"}],',
            '"updates":[{"block":60255961,"lastMove":{"direction":-1,"sizeBps":6,"timestamp":1795240621},',
            '"price":1560124623035289888359,"reason":"first","sqrtPriceX96":3129386677717266263201080,',
            '"timestamp":1795240801,"ts":1795240801}]}'
        );
        EventRef[] memory e = abi.decode(vm.parseJson(json, ".events"), (EventRef[]));
        SwapRow[] memory s = abi.decode(vm.parseJson(json, ".swaps"), (SwapRow[]));
        UpdateRow[] memory u = abi.decode(vm.parseJson(json, ".updates"), (UpdateRow[]));
        assertEq(e.length, 2);
        assertEq(e[1].blockNumber, 60_255_962);
        assertEq(e[1].kind, 1);
        assertEq(e[1].ts, 1_795_240_802);
        assertEq(s[0].amount0, -1e18);
        assertEq(s[0].amount1, 3_995_120_000);
        assertEq(s[0].fee, 3499);
        assertEq(s[0].liquidity, 1_148_005_688_801_515_171);
        assertEq(s[0].logIndex, 7);
        assertEq(s[0].sender, 0x0000000000E6A41aE0E9b9369378DeDc44b46022);
        assertEq(s[0].sqrtPriceX96, 5_010_828_967_500_958_623_728_276);
        assertEq(s[0].tick, -195_512);
        assertEq(s[0].txHash, 0x3d59fc1c8ced6b0bfddf26785acf7a0e51fb93b607c4ad49ff76319487ddfbe2);
        assertEq(u[0].lastMove.direction, -1);
        assertEq(u[0].lastMove.sizeBps, 6);
        assertEq(u[0].lastMove.timestamp, 1_795_240_621);
        assertEq(u[0].price, 1_560_124_623_035_289_888_359);
        assertEq(u[0].reason, "first");
        assertEq(u[0].timestamp, 1_795_240_801);
    }

    function test_decode_emptyKindArrays() public pure {
        string memory json = '{"events":[],"swaps":[],"updates":[]}';
        assertEq(abi.decode(vm.parseJson(json, ".events"), (EventRef[])).length, 0);
        assertEq(abi.decode(vm.parseJson(json, ".swaps"), (SwapRow[])).length, 0);
        assertEq(abi.decode(vm.parseJson(json, ".updates"), (UpdateRow[])).length, 0);
    }

    // ------------------------------------------------------------------ oracle pushes
    function _row(uint256 price, uint256 ts) internal pure returns (UpdateRow memory r) {
        r.price = price;
        r.sqrtPriceX96 = priceToSqrtPriceX96(price);
        r.timestamp = ts;
        r.ts = ts;
    }

    function test_pushUpdate_acceptedThenChangeTooLargeRejected() public {
        (uint256 outcome,) = pushUpdate(_row(4000e18, T0));
        assertEq(outcome, 0, "first update accepted");
        assertEq(realOracle.read().price, 4000e18);
        vm.warp(T0 + 1);
        // +3% one second later: over maxChangeBps 150 + 5 bps/s recovery.
        (uint256 outcome2, bytes4 sel) = pushUpdate(_row(4120e18, T0 + 1));
        assertEq(outcome2, 1, "rejected");
        assertEq(sel, IPriceOracle.PriceOracle__ChangeTooLarge.selector);
        assertEq(realOracle.read().price, 4000e18, "stored price unchanged");
    }

    function test_signUpdate_sortedQuorumSignatures() public view {
        PriceUpdate memory u = PriceUpdate(4000e18, priceToSqrtPriceX96(4000e18), T0, LastMove(0, 0, 0));
        bytes[] memory sigs = signUpdate(u);
        assertEq(sigs.length, QUORUM);
        bytes32 digest = realOracle.hashUpdate(u);
        address prev;
        for (uint256 i; i < sigs.length; ++i) {
            assertEq(sigs[i].length, 65);
            address signer = ECDSA.recover(digest, sigs[i]);
            assertGt(uint160(signer), uint160(prev), "sorted ascending");
            prev = signer;
        }
    }

    function test_onUpdate_rejectedCountedAndWritten() public {
        outDir = "replay/out/results/unit";
        vm.createDir(outDir, true);
        resultsPath = string.concat(outDir, "/results.jsonl");
        if (vm.exists(resultsPath)) vm.removeFile(resultsPath);
        _onUpdate(_row(4000e18, T0));
        vm.warp(T0 + 1);
        _onUpdate(_row(4120e18, T0 + 1));
        assertEq(stats.updates, 2);
        assertEq(stats.updatesAccepted, 1);
        assertEq(stats.updatesRejected, 1);
        assertEq(stats.rejectedChangeTooLarge, 1);
        string memory line = vm.readLine(resultsPath);
        assertEq(vm.parseJsonString(line, ".outcome"), "rejected");
        assertEq(vm.parseJsonUint(line, ".latencyS"), 1);
        assertEq(vm.parseJsonString(line, ".run"), "unit");
    }

    // ------------------------------------------------------------------ swaps
    function test_swapInput_mapping() public pure {
        SwapRow memory s;
        s.amount0 = -5e17;
        s.amount1 = 2000e6;
        (bool ok, bool zfo, uint256 amt) = swapInput(s);
        assertTrue(ok && zfo);
        assertEq(amt, 5e17, "ETH sell: exact input of the ETH paid");
        s.amount0 = 5e17;
        s.amount1 = -2000e6;
        (ok, zfo, amt) = swapInput(s);
        assertTrue(ok && !zfo);
        assertEq(amt, 2000e6, "ETH buy: exact input of the USDC paid");
        s.amount0 = 0;
        (ok,,) = swapInput(s);
        assertFalse(ok, "zero leg skipped");
        s.amount0 = -1;
        s.amount1 = -1;
        (ok,,) = swapInput(s);
        assertFalse(ok, "both paid: inconsistent");
    }

    function test_differsOver1Bp_and_priceDev() public pure {
        assertFalse(differsOver1Bp(10_000, 10_000));
        assertFalse(differsOver1Bp(10_001, 10_000));
        assertTrue(differsOver1Bp(10_002, 10_000));
        assertTrue(differsOver1Bp(9_998, 10_000));
        assertEq(priceDevBps(SQRT_4000, SQRT_4000), 0);
        // sqrt +0.5% → price ≈ +1.0025% ≈ 100 bps
        uint256 dev = priceDevBps(SQRT_4000 + SQRT_4000 / 200, SQRT_4000);
        assertGe(dev, 99);
        assertLe(dev, 101);
    }

    /// @notice One anchored swap: the pool starts at the anchor, the hook classifies it, and with the pool's
    ///         protocol fee set to the historical one an unflagged exact-input swap matches the historical output
    ///         computed on the same state.
    function test_anchoredSwap_recordsClassification() public {
        pushUpdate(_row(4000e18, T0));
        outDir = "replay/out/results/unit-swap";
        vm.createDir(outDir, true);
        resultsPath = string.concat(outDir, "/results.jsonl");
        if (vm.exists(resultsPath)) vm.removeFile(resultsPath);
        SwapRow memory w; // warm-up: provides the anchor
        w.amount0 = -1e18;
        w.amount1 = 3_990e6;
        w.fee = 3499;
        w.liquidity = 1e15;
        w.sqrtPriceX96 = SQRT_4000;
        w.ts = T0;
        _onSwap(w);
        assertEq(stats.swapsWarmup, 1);
        SwapRow memory s;
        s.amount0 = 1e17;
        s.amount1 = -400e6;
        s.fee = 3499;
        s.liquidity = 1e15;
        s.sqrtPriceX96 = SQRT_4000 + 1e20;
        s.ts = T0 + 1;
        s.blockNumber = 2;
        s.logIndex = 3;
        vm.warp(T0 + 1);
        _onSwap(s);
        assertEq(stats.swapsReplayed, 1);
        assertEq(stats.flagged, 0, "no move recorded: unflagged");
        assertEq(stats.unflaggedVolumeUsdc, 400e6);
        string memory line = vm.readLine(resultsPath);
        assertEq(vm.parseJsonString(line, ".kind"), "swap");
        assertEq(vm.parseJsonUint(line, ".feePips"), 3000);
        assertEq(vm.parseJsonUint(line, ".protocolFeePips"), 500);
        assertEq(vm.parseJsonUint(line, ".amountIn"), 400e6);
    }

    function test_pad5() public pure {
        assertEq(_pad5(0), "00000");
        assertEq(_pad5(42), "00042");
        assertEq(_pad5(12_345), "12345");
    }
}
