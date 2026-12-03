// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {GapTrigger} from "../../src/GapTrigger.sol";
import {LastMove, OracleState} from "../../src/interfaces/CuratedTypes.sol";
import {GasBudget} from "../utils/GasBudget.sol";

import {CallOutGasBase} from "./CallOutGas.t.sol";

/// @title B2 gas: GapTrigger.multiplier through the hook's call-out path (design/review_checklist §3)
/// @dev Inherits `test_gas_beforeSwap_trigger` (worst case ≤ TRIGGER_BUDGET, 4k). `test_gas_beforeSwap_gapTriggerCases`
///      logs every path so the report can quote exact numbers. Run with the default (optimized) profile.
contract GapTriggerGasTest is CallOutGasBase {
    uint160 internal constant SQRT = 4_124_225_011_839_960_000_000_000; // ≈ 2,709.6 USDC/ETH
    uint256 internal constant TRIGGER_CAP = 8_000; // review_checklist §3 cap

    enum Case {
        BuySurcharged, // pool 1 % below the reference, ETH buy
        SellSurcharged, // pool 1 % above the reference, ETH sell
        BuyBase, // pool equal to the reference
        InvalidPrice // oracle price 0 → early return
    }

    GapTrigger internal trigger;
    Case internal current;

    function setUp() public override {
        super.setUp();
        trigger = new GapTrigger(makeAddr("timelock"), 3000, 0, 2e18);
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
        uint256 pool = trigger.poolPrice(SQRT);
        uint256 price = pool;
        if (current == Case.BuySurcharged) price = pool * 101 / 100;
        if (current == Case.SellSurcharged) price = pool * 99 / 100;
        if (current == Case.InvalidPrice) price = 0;
        zeroForOne = current == Case.SellSurcharged;
        amount = -1e18;
        sqrtP = SQRT;
        o = OracleState({price: price, sqrtPriceX96: SQRT, timestamp: 1, lastMove: LastMove(0, 0, 0)});
    }

    function _prepareWorstCase() internal override {
        current = Case.BuySurcharged;
    }

    /// @notice Every path within the 4k budget and the 8k cap; logs in-cap (callee) and caller-side cold costs.
    function test_gas_beforeSwap_gapTriggerCases() public {
        uint256 trivialUsed = _measureTrigger(address(trivial32));
        emit log_named_uint("caller-side, trivial 32-byte callee (SafeCall + encode + cold access)", trivialUsed);
        uint256 worst;
        string[4] memory names = ["buy surcharged", "sell surcharged", "buy base", "invalid price"];
        for (uint256 i; i < 4; ++i) {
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
