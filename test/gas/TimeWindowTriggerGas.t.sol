// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {LastMove, OracleState} from "../../src/interfaces/CuratedTypes.sol";
import {GasBudget} from "../utils/GasBudget.sol";

import {CallOutGasBase} from "./CallOutGas.t.sol";

/// @title B1 gas: TimeWindowTrigger.multiplier measured through the hook's call-out path (design/review_checklist §3)
/// @dev Inherits `test_gas_beforeSwap_trigger` (worst case ≤ TRIGGER_BUDGET, 4k). `test_gas_beforeSwap_triggerCases`
///      logs every path so the report can quote exact numbers. Run with the default (optimized) profile.
contract TimeWindowTriggerGasTest is CallOutGasBase {
    uint256 internal constant NOW = 1_800_000_000;
    uint256 internal constant TRIGGER_CAP = 8_000; // review_checklist §3 cap

    enum Case {
        Surcharged, // every check passes, age computed, returns k
        AgedOut, // every check passes except age > W (same work as Surcharged)
        SmallMove, // direction matches, size ≤ moveBps
        AgainstMove, // direction does not match the swap (first check fails)
        NoMove // direction 0
    }

    TimeWindowTrigger internal trigger;
    Case internal current;

    function setUp() public override {
        super.setUp();
        vm.warp(NOW);
        trigger = new TimeWindowTrigger(makeAddr("timelock"), 12, 5, 2e18);
    }

    function _oracle() internal pure override returns (address) {
        return address(0);
    }

    function _trigger() internal view override returns (address) {
        return address(trigger);
    }

    function _risk() internal pure override returns (address) {
        return address(0);
    }

    function _triggerArgs()
        internal
        view
        override
        returns (bool zeroForOne, int256 amount, uint160 sqrtP, OracleState memory o)
    {
        // Up-move by default; the ETH buy (zeroForOne == false) trades with it.
        LastMove memory mv = LastMove({timestamp: NOW - 3, direction: 1, sizeBps: 6});
        if (current == Case.AgedOut) mv.timestamp = NOW - 13;
        if (current == Case.SmallMove) mv.sizeBps = 5;
        if (current == Case.NoMove) mv = LastMove(0, 0, 0);
        zeroForOne = current == Case.AgainstMove;
        amount = -1e18;
        sqrtP = 4_339_505_179_874_779_489_431_521; // ≈ 3,000 USDC/ETH in pool orientation
        o = OracleState({price: 3_000e18, sqrtPriceX96: sqrtP, timestamp: NOW, lastMove: mv});
    }

    /// @dev Worst case for the inherited `test_gas_beforeSwap_trigger`: the surcharged path.
    function _prepareWorstCase() internal override {
        current = Case.Surcharged;
    }

    /// @notice Every path within the 4k budget and the 8k cap; logs in-cap (callee) and caller-side cold costs.
    function test_gas_beforeSwap_triggerCases() public {
        uint256 trivialUsed = _measureTrigger(address(trivial32));
        emit log_named_uint("caller-side, trivial 32-byte callee (SafeCall + encode + cold access)", trivialUsed);
        uint256 worst;
        string[5] memory names = ["surcharged", "aged out", "small move", "against move", "no move"];
        for (uint256 i; i < 5; ++i) {
            current = Case(i);
            uint256 used = _measureTrigger(address(trigger));
            uint256 inCap = _inCap(used, trivialUsed);
            emit log_named_uint(string.concat(names[i], ": caller-side"), used);
            emit log_named_uint(string.concat(names[i], ": in-cap"), inCap);
            assertLe(inCap, GasBudget.TRIGGER_BUDGET, names[i]);
            if (inCap > worst) worst = inCap;
        }
        emit log_named_uint("worst in-cap", worst);
        assertLe(worst, TRIGGER_CAP);
    }
}
