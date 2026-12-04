// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {
    ORACLE_READ_RETURN_LENGTH,
    OracleState,
    RISK_RECORD_RETURN_LENGTH,
    SwapRecord,
    TRIGGER_RETURN_LENGTH
} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";
import {GasBudget} from "../utils/GasBudget.sol";

/// @dev Makes the hook's three call-outs exactly as the hook does (encode + SafeCall) and returns the gas each used,
///      measured from the caller's side (includes cold account access, encoding, SafeCall, the callee and the copy).
contract CallOutMeter {
    function oracle(address target, uint256 cap) external view returns (uint256 used, bool ok) {
        uint256 g = gasleft();
        (ok,) = SafeCall.staticcallExact(target, cap, abi.encodeCall(IPriceOracle.read, ()), ORACLE_READ_RETURN_LENGTH);
        used = g - gasleft();
    }

    function trigger(address target, uint256 cap, bool zeroForOne, int256 amount, uint160 sqrtP, OracleState memory o)
        external
        view
        returns (uint256 used, bool ok)
    {
        uint256 g = gasleft();
        (ok,) = SafeCall.staticcallExact(
            target,
            cap,
            abi.encodeCall(IToxicityTrigger.multiplier, (zeroForOne, amount, sqrtP, o)),
            TRIGGER_RETURN_LENGTH
        );
        used = g - gasleft();
    }

    function risk(address target, uint256 cap, SwapRecord memory r) external returns (uint256 used, bool ok) {
        uint256 g = gasleft();
        (ok,) = SafeCall.callExact(target, cap, abi.encodeCall(IRiskEngine.recordSwap, (r)), RISK_RECORD_RETURN_LENGTH);
        used = g - gasleft();
    }
}

/// @dev Cheapest possible callee: returns `len` zero bytes for any call. Measures the caller-side overhead.
contract TrivialCallee {
    uint256 internal immutable len;

    constructor(uint256 len_) {
        len = len_;
    }

    fallback() external {
        uint256 n = len;
        assembly ("memory-safe") {
            return(0, n)
        }
    }
}

/// @title CallOutGasBase — the swap-path gas targets, asserted against the real oracle, trigger and RiskEngine
/// @notice Abstract: a lane makes it concrete by overriding the getters for the contracts it has (address(0) skips
///         that callee). C2 provides `_risk()`; D3 provides all three (A1 oracle, B1 trigger, C2 RiskEngine) and the
///         worst-case state (fresh oracle, qualifying move, surcharged swap). Every address is cooled before it is
///         measured, so numbers match the first swap in a block.
abstract contract CallOutGasBase is Test {
    uint256 internal constant MEASURE_CAP = 1_000_000;

    CallOutMeter internal meter;
    TrivialCallee internal trivial192;
    TrivialCallee internal trivial32;

    function _oracle() internal virtual returns (address);
    function _trigger() internal virtual returns (address);
    function _risk() internal virtual returns (address);

    /// @dev Put the system in the most expensive realistic state (e.g. counters already non-zero, surcharge path).
    function _prepareWorstCase() internal virtual {}

    function _triggerArgs()
        internal
        view
        virtual
        returns (bool zeroForOne, int256 amount, uint160 sqrtP, OracleState memory o)
    {}

    function _swapRecord() internal view virtual returns (SwapRecord memory r) {}

    function setUp() public virtual {
        meter = new CallOutMeter();
        trivial192 = new TrivialCallee(192);
        trivial32 = new TrivialCallee(32);
    }

    // ------------------------------------------------------------------ measurements

    function _measureOracle(address target) internal returns (uint256 used) {
        vm.cool(target);
        bool ok;
        (used, ok) = meter.oracle(target, MEASURE_CAP);
        assertTrue(ok, "oracle call-out failed");
    }

    function _measureTrigger(address target) internal returns (uint256 used) {
        (bool z, int256 a, uint160 s, OracleState memory o) = _triggerArgs();
        vm.cool(target);
        bool ok;
        (used, ok) = meter.trigger(target, MEASURE_CAP, z, a, s, o);
        assertTrue(ok, "trigger call-out failed");
    }

    function _measureRisk(address target) internal returns (uint256 used) {
        SwapRecord memory r = _swapRecord();
        vm.cool(target);
        bool ok;
        (used, ok) = meter.risk(target, MEASURE_CAP, r);
        assertTrue(ok, "risk call-out failed");
    }

    /// @dev Gas used inside the callee ≈ caller-side cost − caller-side cost against a trivial callee.
    function _inCap(uint256 used, uint256 trivialUsed) internal pure returns (uint256) {
        return used > trivialUsed ? used - trivialUsed : 0;
    }

    // ------------------------------------------------------------------ targets

    function test_gas_beforeSwap_oracleRead() public {
        address o = _oracle();
        if (o == address(0)) vm.skip(true);
        _prepareWorstCase();
        uint256 inCap = _inCap(_measureOracle(o), _measureOracle(address(trivial192)));
        assertLe(inCap, GasBudget.ORACLE_READ_BUDGET, "oracle read over budget");
    }

    function test_gas_beforeSwap_trigger() public {
        address t = _trigger();
        if (t == address(0)) vm.skip(true);
        _prepareWorstCase();
        uint256 inCap = _inCap(_measureTrigger(t), _measureTrigger(address(trivial32)));
        assertLe(inCap, GasBudget.TRIGGER_BUDGET, "trigger over budget");
    }

    function test_gas_afterSwap_recordSwap() public {
        address k = _risk();
        if (k == address(0)) vm.skip(true);
        _prepareWorstCase();
        uint256 used = _measureRisk(k);
        uint256 inCap = _inCap(used, _measureRisk(address(trivial192)));
        assertLe(used, GasBudget.MAX_RECORD_SWAP, "recordSwap over 40k (owner target)");
        assertLe(inCap, GasBudget.RECORD_SWAP_BUDGET, "recordSwap over its share of the margin budget");
    }

    /// @notice Logs every available callee's caller-side and in-cap gas (the inputs to the default caps), and checks
    ///         that each worst-case call succeeds within its final default cap (GasBudget.*_CAP).
    function test_gas_callOuts_finalCaps() public {
        (address o, address t, address k) = (_oracle(), _trigger(), _risk());
        if (o == address(0) && t == address(0) && k == address(0)) vm.skip(true);
        _prepareWorstCase();
        bool ok;
        if (o != address(0)) {
            uint256 used = _measureOracle(o);
            emit log_named_uint("oracle caller-side", used);
            emit log_named_uint("oracle in-cap", _inCap(used, _measureOracle(address(trivial192))));
            vm.cool(o);
            (, ok) = meter.oracle(o, GasBudget.ORACLE_CAP);
            assertTrue(ok, "oracle fails within ORACLE_CAP");
        }
        if (t != address(0)) {
            uint256 used = _measureTrigger(t);
            emit log_named_uint("trigger caller-side", used);
            emit log_named_uint("trigger in-cap", _inCap(used, _measureTrigger(address(trivial32))));
            (bool z, int256 a, uint160 sp, OracleState memory os) = _triggerArgs();
            vm.cool(t);
            (, ok) = meter.trigger(t, GasBudget.TRIGGER_CAP, z, a, sp, os);
            assertTrue(ok, "trigger fails within TRIGGER_CAP");
        }
        if (k != address(0)) {
            uint256 snap = vm.snapshotState();
            uint256 used = _measureRisk(k);
            emit log_named_uint("recordSwap caller-side", used);
            emit log_named_uint("recordSwap in-cap", _inCap(used, _measureRisk(address(trivial192))));
            vm.revertToState(snap);
            SwapRecord memory r = _swapRecord();
            vm.cool(k);
            (, ok) = meter.risk(k, GasBudget.RISK_CAP, r);
            assertTrue(ok, "recordSwap fails within RISK_CAP");
        }
    }

    /// @notice All three together: spend ≤ 60k and, with caps = 2× measured, integrator margin ≤ 120k.
    function test_gas_afterSwap_callOutsTotal() public {
        (address o, address t, address k) = (_oracle(), _trigger(), _risk());
        if (o == address(0) || t == address(0) || k == address(0)) vm.skip(true);
        _prepareWorstCase();
        uint256 uo = _measureOracle(o);
        uint256 ut = _measureTrigger(t);
        uint256 uk = _measureRisk(k);
        assertLe(uo + ut + uk, GasBudget.MAX_CALLOUT_SPEND, "call-outs spend over 60k");

        (uint256 co, uint256 ct, uint256 ck) = GasBudget.capsFor(
            _inCap(uo, _measureOracle(address(trivial192))),
            _inCap(ut, _measureTrigger(address(trivial32))),
            _inCap(uk, _measureRisk(address(trivial192)))
        );
        assertLe(GasBudget.integratorMargin(co, ct, ck), GasBudget.MAX_INTEGRATOR_MARGIN, "margin over 120k");
    }
}

/// @title Live checks: the budget is self-consistent and SafeCall's own overhead fits it.
contract GasBudgetTest is Test {
    CallOutMeter internal meter;
    TrivialCallee internal trivial192;
    TrivialCallee internal trivial32;

    function setUp() public {
        meter = new CallOutMeter();
        trivial192 = new TrivialCallee(192);
        trivial32 = new TrivialCallee(32);
    }

    /// @notice Budgets × CAP_FACTOR give a margin ≤ 120k, and recordSwap's budget is within the 40k target.
    function test_gas_budget_budgetsMeetMarginTarget() public pure {
        (uint256 co, uint256 ct, uint256 ck) =
            GasBudget.capsFor(GasBudget.ORACLE_READ_BUDGET, GasBudget.TRIGGER_BUDGET, GasBudget.RECORD_SWAP_BUDGET);
        assertLe(GasBudget.integratorMargin(co, ct, ck), GasBudget.MAX_INTEGRATOR_MARGIN);
        assertLe(GasBudget.RECORD_SWAP_BUDGET, GasBudget.MAX_RECORD_SWAP);
    }

    /// @notice Budgets + measured cold caller-side overhead of the three call-outs ≤ 60k spend.
    function test_gas_budget_budgetsPlusOverheadMeetSpendTarget() public {
        uint256 overhead = _coldOverhead();
        uint256 spend =
            GasBudget.ORACLE_READ_BUDGET + GasBudget.TRIGGER_BUDGET + GasBudget.RECORD_SWAP_BUDGET + overhead;
        emit log_named_uint("caller-side overhead, 3 cold call-outs", overhead);
        assertLe(spend, GasBudget.MAX_CALLOUT_SPEND);
    }

    /// @notice SafeCall + encoding + cold account access per call-out, with a callee that does nothing.
    function test_gas_safeCall_coldOverhead() public {
        assertLe(_coldOverhead(), 12_000, "3 call-outs: cold access 3 x 2,600 + encoding + SafeCall");
    }

    /// @notice The final default caps (D5: 2 × the max measured in-cap cost) meet the margin and sum targets.
    function test_gas_budget_finalCapsMeetMarginTarget() public {
        uint256 m = GasBudget.integratorMargin(GasBudget.ORACLE_CAP, GasBudget.TRIGGER_CAP, GasBudget.RISK_CAP);
        emit log_named_uint("integrator margin at the final caps", m);
        assertLe(m, GasBudget.MAX_INTEGRATOR_MARGIN);
        assertLe(GasBudget.ORACLE_CAP + GasBudget.TRIGGER_CAP + GasBudget.RISK_CAP, 96_000, "sum of caps");
    }

    function test_gas_budget_marginFormula() public pure {
        // Provisional caps of ARCHITECTURE v1.4 (30k/30k/150k) needed ≈ 243k; the new budget needs < 120k.
        assertGt(GasBudget.integratorMargin(30_000, 30_000, 150_000), 240_000);
        assertLt(GasBudget.integratorMargin(12_000, 11_000, 73_000), 120_000);
    }

    function _coldOverhead() internal returns (uint256) {
        OracleState memory o;
        SwapRecord memory r;
        vm.cool(address(trivial192));
        (uint256 a,) = meter.oracle(address(trivial192), 100_000);
        vm.cool(address(trivial32));
        (uint256 b,) = meter.trigger(address(trivial32), 100_000, false, 1e18, 1, o);
        vm.cool(address(trivial192));
        (uint256 c,) = meter.risk(address(trivial192), 100_000, r);
        return a + b + c;
    }
}

/// @title Plumbing check for CallOutGasBase: trivial callees (in-cap cost 0) must pass every target.
/// @dev Replaced in spirit by the real instances in C2 (`_risk`) and D3 (all three); kept so the base stays exercised.
contract CallOutGasPlumbingTest is CallOutGasBase {
    TrivialCallee internal o192;
    TrivialCallee internal t32;
    TrivialCallee internal k192;

    function setUp() public override {
        super.setUp();
        o192 = new TrivialCallee(192);
        t32 = new TrivialCallee(32);
        k192 = new TrivialCallee(192);
    }

    function _oracle() internal view override returns (address) {
        return address(o192);
    }

    function _trigger() internal view override returns (address) {
        return address(t32);
    }

    function _risk() internal view override returns (address) {
        return address(k192);
    }
}
