// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {CounterMoveDiscount} from "../../src/CounterMoveDiscount.sol";
import {LastMove, OracleState} from "../../src/interfaces/CuratedTypes.sol";
import {TriggerRules} from "../../src/libraries/TriggerRules.sol";
import {GasBudget} from "../utils/GasBudget.sol";

import {CallOutGasBase} from "./CallOutGas.t.sol";

/// @dev Shared swap/oracle states for the B3 gas tests. Pool ≈ 2,709.6 USDC/ETH; base fee 3000, δ = 0.
abstract contract B3GasStates is CallOutGasBase {
    uint256 internal constant NOW = 1_800_000_000;
    uint160 internal constant SQRT = 4_124_225_011_839_960_000_000_000;
    uint256 internal constant TRIGGER_CAP = 11_000; // review_checklist §3 cap (owner decision: budget 5.5k, cap 11k)

    enum S {
        WithMoveAndGap, // ETH buy after an up-move, pool 1 % below the reference: TW and Gap fire
        WithMoveOnly, // ETH buy after an up-move, pool = reference: TW fires, Gap evaluated and does not
        GapOnly, // ETH buy, no move, pool 1 % below: Gap fires
        AgainstMove, // ETH sell after an up-move, pool = reference: no surcharge, CounterMove fires
        Nothing, // no move, pool = reference: every enabled rule evaluated, none fires
        InvalidPrice // oracle price 0, no move: Gap cannot evaluate
    }

    S internal state;

    function _setUpTime() internal {
        vm.warp(NOW);
    }

    function _args(uint256 pool)
        internal
        view
        returns (bool zeroForOne, int256 amount, uint160 sqrtP, OracleState memory o)
    {
        LastMove memory up = LastMove({timestamp: NOW - 3, direction: 1, sizeBps: 6});
        LastMove memory none = LastMove(0, 0, 0);
        uint256 price = pool;
        LastMove memory mv = none;
        if (state == S.WithMoveAndGap) (mv, price) = (up, pool * 101 / 100);
        if (state == S.WithMoveOnly) mv = up;
        if (state == S.GapOnly) price = pool * 101 / 100;
        if (state == S.AgainstMove) (mv, zeroForOne) = (up, true);
        if (state == S.InvalidPrice) price = 0;
        amount = -1e18;
        sqrtP = SQRT;
        o = OracleState({price: price, sqrtPriceX96: SQRT, timestamp: NOW, lastMove: mv});
    }

    function _report(address target, string[6] memory names, uint256 n) internal returns (uint256 worst) {
        uint256 trivialUsed = _measureTrigger(address(trivial32));
        emit log_named_uint("caller-side, trivial 32-byte callee (SafeCall + encode + cold access)", trivialUsed);
        for (uint256 i; i < n; ++i) {
            state = S(i);
            uint256 used = _measureTrigger(target);
            uint256 inCap = _inCap(used, trivialUsed);
            emit log_named_uint(string.concat(names[i], ": caller-side"), used);
            emit log_named_uint(string.concat(names[i], ": in-cap"), inCap);
            if (inCap > worst) worst = inCap;
        }
        emit log_named_uint("worst in-cap", worst);
    }

    function _oracle() internal pure override returns (address) {
        return address(0);
    }

    function _risk() internal pure override returns (address) {
        return address(0);
    }
}

/// @title B3 gas: CompositeTrigger with ALL rules enabled (worst case), every path, cold, optimizer on.
contract CompositeTriggerGasTest is B3GasStates {
    CompositeTrigger internal trigger;

    function setUp() public override {
        super.setUp();
        _setUpTime();
        address admin = makeAddr("timelock");
        trigger = new CompositeTrigger(admin, 3000, 0);
        vm.startPrank(admin);
        trigger.setGapRule(true, 0, 2e18);
        trigger.setCounterMoveRule(true, 12, 5, 0.9e18);
        vm.stopPrank();
    }

    function _trigger() internal view override returns (address) {
        return address(trigger);
    }

    function _triggerArgs()
        internal
        view
        override
        returns (bool zeroForOne, int256 amount, uint160 sqrtP, OracleState memory o)
    {
        return _args(TriggerRules.poolPrice(SQRT));
    }

    function _prepareWorstCase() internal override {
        state = S.AgainstMove;
    }

    function test_gas_beforeSwap_compositeAllRulesCases() public {
        string[6] memory names = [
            "all on, with move + gap (k)",
            "all on, with move only (k)",
            "all on, gap only (k)",
            "all on, against move (discount)",
            "all on, nothing fires",
            "all on, invalid price"
        ];
        uint256 worst = _report(address(trigger), names, 6);
        assertLe(
            worst, GasBudget.TRIGGER_BUDGET, "composite worst case over the trigger budget (GasBudget.TRIGGER_BUDGET)"
        );
        assertLe(worst, TRIGGER_CAP);
    }
}

/// @title B3 gas: CounterMoveDiscount enabled, every path.
contract CounterMoveDiscountGasTest is B3GasStates {
    CounterMoveDiscount internal trigger;

    function setUp() public override {
        super.setUp();
        _setUpTime();
        address admin = makeAddr("timelock");
        trigger = new CounterMoveDiscount(admin);
        vm.startPrank(admin);
        trigger.setEnabled(true);
        trigger.setDiscount(0.9e18);
        vm.stopPrank();
    }

    function _trigger() internal view override returns (address) {
        return address(trigger);
    }

    function _triggerArgs()
        internal
        view
        override
        returns (bool zeroForOne, int256 amount, uint160 sqrtP, OracleState memory o)
    {
        return _args(1);
    }

    function _prepareWorstCase() internal override {
        state = S.AgainstMove;
    }

    function test_gas_beforeSwap_counterMoveCases() public {
        string[6] memory names =
            ["with move", "with move (2)", "no move", "against move (discount)", "nothing", "invalid price"];
        uint256 worst = _report(address(trigger), names, 6);
        assertLe(worst, GasBudget.TRIGGER_BUDGET);
        assertLe(worst, TRIGGER_CAP);
    }
}
