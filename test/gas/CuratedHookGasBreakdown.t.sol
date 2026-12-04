// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm} from "forge-std/Vm.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {
    ALERT_RISK_FAILED,
    FEE_REASON_SURCHARGED,
    HedgeIntent,
    HookConfig,
    ORACLE_READ_RETURN_LENGTH,
    OracleState,
    RISK_FLAG_HEDGE_NEEDED,
    RISK_FLAG_LEFT_RANGE,
    RISK_RECORD_RETURN_LENGTH,
    RiskUpdate,
    SwapRecord,
    TRIGGER_RETURN_LENGTH,
    WAD
} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {HedgeBand} from "../../src/libraries/HedgeBand.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {NoOpV1Hook} from "../mocks/NoOpV1Hook.sol";
import {CuratedHookHarness} from "../utils/CuratedHookHarness.sol";
import {RealA1Base} from "./CuratedHookGas.t.sol";

/// @dev A trivial RiskEngine stand-in: 192 zero bytes for any call (the reference callee for "call overhead").
contract Trivial192 {
    fallback(bytes calldata) external returns (bytes memory) {
        return new bytes(192);
    }
}

/// @dev MEASUREMENT ONLY. CuratedHook with gasleft() checkpoints: beforeSwap is the real one, timed as a whole;
///      afterSwap mirrors CuratedHook._afterSwap / _recordRisk step by step (same calls, same order) so each step can
///      be timed. The checkpoints are emitted as ProbeGas events after the timed code, so they are not inside any
///      step. If CuratedHook._afterSwap or _recordRisk changes, this mirror must change with it.
contract CuratedHookGasProbe is CuratedHookHarness {
    using StateLibrary for IPoolManager;

    event ProbeGas(bytes32 indexed step, uint256 gas);

    address public trivialRisk;

    constructor(
        IPoolManager pm,
        address admin,
        Currency usdc_,
        IPriceOracle oracle_,
        IToxicityTrigger trigger_,
        IRiskEngine riskEngine_,
        HookConfig memory config_
    ) CuratedHookHarness(pm, admin, usdc_, oracle_, trigger_, riskEngine_, config_) {}

    function setTrivialRisk(address t) external {
        trivialRisk = t;
    }

    function _beforeSwap(address a, PoolKey calldata k, SwapParams calldata p, bytes calldata h)
        internal
        override
        returns (bytes4 s, BeforeSwapDelta d, uint24 f)
    {
        uint256 g = gasleft();
        (s, d, f) = super._beforeSwap(a, k, p, h);
        emit ProbeGas("beforeSwap body", g - gasleft());
    }

    function _afterSwap(address, PoolKey calldata, SwapParams calldata params, BalanceDelta delta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        uint256[12] memory g;
        g[0] = gasleft();
        Pricing memory p = _swapPricing();
        g[1] = gasleft();
        (uint160 sqrtPriceAfter, int24 tickAfter,,) = poolManager.getSlot0(_id);
        g[2] = gasleft();
        SwapRecord memory r = SwapRecord({
            zeroForOne: params.zeroForOne,
            amount0: delta.amount0(),
            amount1: delta.amount1(),
            feePips: p.fee,
            multiplierWad: p.multiplierWad,
            flagged: p.multiplierWad > WAD,
            oraclePrice: p.oraclePrice,
            oracleAge: p.oracleOk ? p.oracleAge : type(uint256).max,
            sqrtPriceX96After: sqrtPriceAfter,
            tickAfter: tickAfter,
            feeReason: p.reason
        });
        g[3] = gasleft();
        // ---- mirror of _recordRisk
        bytes memory data = abi.encodeCall(IRiskEngine.recordSwap, (r));
        g[4] = gasleft();
        SlotC memory c = _c;
        (bool ok, bytes memory ret) =
            SafeCall.callExact(address(c.riskEngine), c.riskGas, data, RISK_RECORD_RETURN_LENGTH);
        g[5] = gasleft();
        RiskUpdate memory u;
        if (ok) {
            u = abi.decode(ret, (RiskUpdate));
            ok = _validRiskUpdate(u);
        }
        g[6] = gasleft();
        if (!ok) {
            emit Alert(_id, ALERT_RISK_FAILED, 0);
        } else if (u.flags & RISK_FLAG_HEDGE_NEEDED != 0) {
            (, HedgeIntent memory intent) = HedgeBand.fromUpdate(u);
            emit HedgeIntentRaised(intent);
        }
        g[7] = gasleft();
        if (ok && u.flags & RISK_FLAG_LEFT_RANGE != 0) {
            // forge-lint: disable-next-line(unsafe-typecast) — bounded by _validRiskUpdate.
            emit OutOfRange(_id, r.tickAfter, int24(u.tickLower), int24(u.tickUpper));
        }
        g[8] = gasleft();
        // ---- end of mirror
        emit SwapClassified(
            _id, r.zeroForOne, r.amount0, r.amount1, r.feePips, r.multiplierWad, r.flagged, r.oracleAge, r.feeReason
        );
        g[9] = gasleft();
        _alerts(p, sqrtPriceAfter);
        g[10] = gasleft();

        emit ProbeGas("afterSwap body", g[0] - g[10]);
        emit ProbeGas("transient pricing read", g[0] - g[1]);
        emit ProbeGas("post-swap slot0 read", g[1] - g[2]);
        emit ProbeGas("SwapRecord build", g[2] - g[3]);
        emit ProbeGas("recordSwap abi encode", g[3] - g[4]);
        emit ProbeGas("recordSwap call (caller-side)", g[4] - g[5]);
        emit ProbeGas("RiskUpdate decode+validate", g[5] - g[6]);
        emit ProbeGas("HedgeIntent or RISK_FAILED evt", g[6] - g[7]);
        emit ProbeGas("OutOfRange event", g[7] - g[8]);
        emit ProbeGas("SwapClassified event", g[8] - g[9]);
        emit ProbeGas("alerts", g[9] - g[10]);

        // Reference: the same SafeCall to a cold trivial callee (call overhead without the engine's own work).
        address t = trivialRisk;
        if (t != address(0)) {
            g[11] = gasleft();
            SafeCall.callExact(t, c.riskGas, data, RISK_RECORD_RETURN_LENGTH);
            emit ProbeGas("trivial call (caller-side)", g[11] - gasleft());
        }
        return (this.afterSwap.selector, 0);
    }
}

/// @title D4 gas breakdown (logged, nothing asserted): per-step afterSwap gas from the probe, and the hook's marginal
///        gas per whole swap over a no-op-hook pool and a hookless pool with the same liquidity and fee (3000).
/// @dev Same setup as the `test_gas_swap_*` / `test_gas_afterSwap_*` snapshots: mock oracle and trigger, the real C2
///      RiskEngine at the 73k cap, one earlier swap (steady state), hedged inside the band. Whole-swap numbers are
///      caller-side `gasleft()` deltas around the router call (isolate = true: each swap is its own transaction).
abstract contract GasBreakdownBase is RealA1Base {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    bool internal probe;
    PoolKey internal hookKey;
    PoolKey internal noopKey;
    PoolKey internal plainKey;
    Trivial192 internal trivial;

    /// @dev Hook pool (probe or plain hook; mock or all-real call-outs) plus the two baseline pools, all warmed.
    function _setUpPools(bool allReal) internal {
        _setUpRealRisk();
        if (allReal) _goAllReal();
        hookKey = key;
        if (probe) {
            trivial = new Trivial192();
            CuratedHookGasProbe(address(curatedHook)).setTrivialRisk(address(trivial));
        }
        _warm(hookKey);
        (uint160 sqrtP,,,) = manager.getSlot0(poolId);
        _setHedge(-engine.deltaBookAt(sqrtP));

        // Baselines: same price, same seed liquidity, static fee 3000.
        NoOpV1Hook noop = NoOpV1Hook(deployV1Hook(abi.encodePacked(type(NoOpV1Hook).creationCode, abi.encode(manager))));
        noopKey = _baselinePool(IHooks(address(noop)));
        plainKey = _baselinePool(IHooks(address(0)));
        key = hookKey;
        poolId = hookKey.toId();
        if (allReal) {
            warpBy(1);
            _pushA1(1); // fresh up-move: the measured ETH buy is surcharged by B1
        }
    }

    function _hookInitCode() internal view override returns (bytes memory) {
        if (!probe) return super._hookInitCode();
        return abi.encodePacked(
            type(CuratedHookGasProbe).creationCode,
            abi.encode(
                manager,
                address(this),
                Currency.wrap(address(usdc)),
                IPriceOracle(address(oracle)),
                IToxicityTrigger(address(mockTrigger)),
                IRiskEngine(address(mockRisk)),
                defaultHookConfig()
            )
        );
    }

    function _baselinePool(IHooks h) internal returns (PoolKey memory k) {
        k = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(usdc)),
            fee: 3000,
            tickSpacing: TICK_SPACING,
            hooks: h
        });
        key = k;
        poolId = k.toId();
        manager.initialize(k, TickMath.getSqrtPriceAtTick(START_TICK));
        strategyModifyLiquidity(SEED_TICK_LOWER, SEED_TICK_UPPER, int256(uint256(SEED_LIQUIDITY)), bytes32(0));
        _warm(k);
    }

    /// @dev Caller-side gas of one swap on `k`. Everything the call needs is in memory before the window opens, so no
    ///      cold read of this test contract's storage is measured (the plain `swap` helper reads `key` from storage).
    function _measure(PoolKey memory k, bool zeroForOne, int256 amount) internal returns (uint256 used) {
        address actor = zeroForOne ? alice : bob;
        uint256 value = zeroForOne ? uint256(-amount) : 0;
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: amount,
            sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
        });
        PoolSwapTest.TestSettings memory settings =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        PoolSwapTest router = swapRouter;
        require(address(router).code.length != 0); // warm the router address in this frame (no 2,600 cold charge)
        vm.prank(actor);
        uint256 g = gasleft();
        router.swap{value: value}(k, params, settings, "");
        used = g - gasleft();
    }

    /// @dev Steady state on every pool: a tiny swap in each direction, so no measured swap pays a zero → non-zero
    ///      fee-growth or tick write that the other pools don't.
    function _warm(PoolKey memory k) internal {
        key = k;
        poolId = k.toId();
        swap(bob, false, -1e6);
        swap(alice, true, -1e12);
    }

    function _logProbe(Vm.Log[] memory logs) internal {
        bytes32 sel = CuratedHookGasProbe.ProbeGas.selector;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(curatedHook) && logs[i].topics[0] == sel) {
                emit log_named_uint(string(abi.encodePacked(logs[i].topics[1])), abi.decode(logs[i].data, (uint256)));
            }
        }
    }
}

/// @title D4 gas breakdown (see GasBreakdownBase): mock oracle and trigger, real C2; probe hook.
contract CuratedHookGasBreakdownTest is GasBreakdownBase {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    function setUp() public virtual {
        probe = true;
        _setUpPools(false);
    }

    /// @dev Probe breakdown of one ETH sell on the hook pool.
    function _breakdown() internal virtual {
        coolCallOuts(address(oracle), address(mockTrigger), address(curatedHook.riskEngine()));
        vm.recordLogs();
        swap(alice, true, -int256(ETH_IN));
        _logProbe(vm.getRecordedLogs());
    }

    function test_gas_breakdown_normal() public {
        _breakdown();
    }

    function test_gas_breakdown_surcharged() public {
        mockTrigger.setMultiplier(2e18);
        _breakdown();
    }

    function test_gas_breakdown_hedgeIntent() public {
        _setHedge(0);
        _breakdown();
    }

    function test_gas_breakdown_outOfRange() public {
        _pushPosition(START_TICK - 20, START_TICK + 20, 0);
        _breakdown();
    }

    function test_gas_breakdown_riskFailed() public {
        mockRisk.setMode(FailureModes.Mode.BurnGas);
        curatedHook.setRiskEngine(IRiskEngine(address(mockRisk)));
        _breakdown();
    }

    /// @notice The measurement does not depend on what was measured before it in the same test.
    function test_gas_breakdown_orderIndependent() public {
        uint256 first = _measure(noopKey, false, -int256(USDC_IN));
        _measure(hookKey, false, -int256(USDC_IN));
        _measure(plainKey, false, -int256(USDC_IN));
        _measure(hookKey, true, -int256(ETH_IN));
        uint256 again = _measure(noopKey, false, -int256(USDC_IN));
        emit log_named_uint("no-op hook pool, ETH buy, first", first);
        emit log_named_uint("no-op hook pool, ETH buy, after other swaps", again);
        assertApproxEqAbs(first, again, 200, "order-independent within 200 gas");
    }

    /// @notice Baselines for both directions used in the tables (ETH sell 0.5 ETH, ETH buy 1,500 USDC).
    function test_gas_breakdown_baselines() public {
        emit log_named_uint("no-op hook pool, ETH sell", _measure(noopKey, true, -int256(ETH_IN)));
        emit log_named_uint("hookless pool, ETH sell", _measure(plainKey, true, -int256(ETH_IN)));
        emit log_named_uint("no-op hook pool, ETH buy", _measure(noopKey, false, -int256(USDC_IN)));
        emit log_named_uint("hookless pool, ETH buy", _measure(plainKey, false, -int256(USDC_IN)));
    }
}

/// @title Whole-swap caller-side gas of the REAL hook (no probe) per case, next to the no-op-hook baseline, for the
///        marginal column of the D4 tables. Logged only.
contract CuratedHookMarginalGasTest is CuratedHookGasBreakdownTest {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    function setUp() public override {
        probe = false;
        _setUpPools(false);
    }

    function _breakdown() internal override {
        coolCallOuts(address(oracle), address(mockTrigger), address(curatedHook.riskEngine()));
        uint256 hookUsed = _measure(hookKey, true, -int256(ETH_IN));
        uint256 base = _measure(noopKey, true, -int256(ETH_IN));
        emit log_named_uint("hookless pool, whole swap", _measure(plainKey, true, -int256(ETH_IN)));
        emit log_named_uint("hook pool, whole swap", hookUsed);
        emit log_named_uint("no-op hook pool, whole swap", base);
        emit log_named_uint("marginal over no-op hook", hookUsed - base);
    }
}

/// @title All three real call-outs (A1 2-of-3, B1, C2 at the budget caps), probe: per-step gas of the surcharged
///        ETH buy (the I5 data point), and the in-situ recordSwap caller-side cost.
contract CuratedHookAllRealBreakdownTest is CuratedHookGasBreakdownTest {
    function setUp() public override {
        probe = true;
        _setUpPools(true);
    }

    function _breakdown() internal override {
        coolCallOuts(address(a1), address(b1), address(engine));
        vm.recordLogs();
        swap(bob, false, -int256(USDC_IN));
        _logProbe(vm.getRecordedLogs());
    }
}

/// @title All three real call-outs, plain hook: whole-swap gas and marginal over the no-op hook (ETH buy), the
///        input for the hook's own per-swap budget (marginal − call-out spend).
contract CuratedHookAllRealMarginalGasTest is CuratedHookGasBreakdownTest {
    function setUp() public override {
        probe = false;
        _setUpPools(true);
    }

    function _breakdown() internal override {
        coolCallOuts(address(a1), address(b1), address(engine));
        uint256 hookUsed = _measure(hookKey, false, -int256(USDC_IN));
        uint256 base = _measure(noopKey, false, -int256(USDC_IN));
        emit log_named_uint("hookless pool, whole swap", _measure(plainKey, false, -int256(USDC_IN)));
        emit log_named_uint("hook pool, whole swap", hookUsed);
        emit log_named_uint("no-op hook pool, whole swap", base);
        emit log_named_uint("marginal over no-op hook", hookUsed - base);
    }
}

/// @title The hook's own gas per swap (owner, D5): asserted budget
/// @notice hookOwn = (whole swap on the hook pool − the same swap on the no-op V1 hook pool) − call-out spend, on the
///         all-real surcharged ETH buy (A1 2-of-3 after a signed update with a fresh up-move, B1, C2 bound to the hook)
///         at the default caps. The spend is the three call-outs made exactly as the hook makes them (encode +
///         SafeCall, cold, caller-side) against the same instances in the same state: oracle.read, trigger.multiplier
///         with the pre-swap pool price and the oracle's state, and recordSwap (as the hook) with the record the hook
///         builds for this swap. recordSwap's state change is rolled back before the swaps are measured.
contract CuratedHookOwnGasTest is GasBreakdownBase {
    using StateLibrary for IPoolManager;

    /// @notice Owner budget for the hook's own work per swap (D5): ≤ 35,000, or ≈ 1.1× the measured value when well
    ///         under. Measured 2026-12-03, all real, surcharged ETH sell: 43,636 before the D5 storage packing,
    ///         23,877 after, so the budget is 1.1 × 23,877 ≈ 26,300.
    uint256 internal constant HOOK_OWN_BUDGET = 26_300;

    function setUp() public {
        probe = false;
        _setUpPools(true);
    }

    function test_gas_hookOwn_allReal() public {
        (uint256 hookOwn, uint256 marginal, uint256 so, uint256 st, uint256 sk) = _hookOwn();
        emit log_named_uint("marginal over the no-op hook", marginal);
        emit log_named_uint("oracle call-out (caller-side)", so);
        emit log_named_uint("trigger call-out (caller-side)", st);
        emit log_named_uint("recordSwap call-out (caller-side)", sk);
        emit log_named_uint("call-out spend", so + st + sk);
        emit log_named_uint("hook own work", hookOwn);
        assertLe(hookOwn, HOOK_OWN_BUDGET, "hook own work over budget");
    }

    function _hookOwn() internal returns (uint256 hookOwn, uint256 marginal, uint256 so, uint256 st, uint256 sk) {
        HookConfig memory c = curatedHook.config();
        (uint160 sqrtBefore,,,) = manager.getSlot0(poolId);
        OracleState memory o = a1.read();

        // The record the hook builds for this swap (peeked, then rolled back).
        uint256 snap = vm.snapshotState();
        BalanceDelta d = swap(bob, false, -int256(USDC_IN));
        (uint160 sqrtAfter, int24 tickAfter,,) = manager.getSlot0(poolId);
        vm.revertToState(snap);
        SwapRecord memory r = SwapRecord({
            zeroForOne: false,
            amount0: d.amount0(),
            amount1: d.amount1(),
            feePips: 6000,
            multiplierWad: 2e18,
            flagged: true,
            oraclePrice: o.price,
            oracleAge: 0,
            sqrtPriceX96After: sqrtAfter,
            tickAfter: tickAfter,
            feeReason: FEE_REASON_SURCHARGED
        });

        snap = vm.snapshotState();
        so = _spendStatic(address(a1), c.oracleGas, abi.encodeCall(IPriceOracle.read, ()), ORACLE_READ_RETURN_LENGTH);
        st = _spendStatic(
            address(b1),
            c.triggerGas,
            abi.encodeCall(IToxicityTrigger.multiplier, (false, -int256(USDC_IN), sqrtBefore, o)),
            TRIGGER_RETURN_LENGTH
        );
        vm.cool(address(engine));
        sk = this.spendRisk(c.riskGas, r);
        vm.revertToState(snap);

        coolCallOuts(address(a1), address(b1), address(engine));
        uint256 hookUsed = _measure(hookKey, false, -int256(USDC_IN));
        uint256 base = _measure(noopKey, false, -int256(USDC_IN));
        marginal = hookUsed - base;
        hookOwn = marginal - (so + st + sk);
    }

    function _spendStatic(address target, uint256 cap, bytes memory data, uint256 len) internal returns (uint256 used) {
        vm.cool(target);
        uint256 g = gasleft();
        (bool ok,) = SafeCall.staticcallExact(target, cap, data, len);
        used = g - gasleft();
        assertTrue(ok, "call-out failed within its cap");
    }

    /// @dev External on purpose: forge runs each top-level call as its own transaction (isolate = true), so the
    ///      engine's SSTOREs are priced as in a real swap (original value = the value at this transaction's start).
    ///      From the test's own frame they would be priced against the test's start and read ≈ 20k too high.
    function spendRisk(uint256 cap, SwapRecord memory r) external returns (uint256 used) {
        address e = address(engine);
        vm.prank(address(curatedHook));
        uint256 g = gasleft();
        (bool ok,) = SafeCall.callExact(e, cap, abi.encodeCall(IRiskEngine.recordSwap, (r)), RISK_RECORD_RETURN_LENGTH);
        used = g - gasleft();
        require(ok, "recordSwap failed within its cap");
    }
}
