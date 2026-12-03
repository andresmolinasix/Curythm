// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    LastMove,
    OracleState
} from "../../src/interfaces/CuratedTypes.sol";
import {FeeClamp} from "../../src/libraries/FeeClamp.sol";

import {BeforeSwapTestBase} from "../unit/CuratedHook.beforeSwap.t.sol";

/// @notice D3 fuzz: no oracle payload and no trigger value can make a swap revert; the fee is always within
///         [minFee, maxFee], equals the FeeClamp reference, and quoteFee equals what the swap is charged.
contract CuratedHookBeforeSwapFuzzTest is BeforeSwapTestBase {
    function setUp() public {
        _setUpPool();
    }

    /// @notice Any 192-byte oracle payload (all six full-width fields) and any multiplier: the swap succeeds, is
    ///         charged exactly the quoted fee, and the fee is within the clamp.
    function testFuzz_anyOracleStateAndMultiplier_neverReverts(
        uint256 price,
        uint256 sqrtPriceX96,
        uint256 timestamp,
        uint256 moveTs,
        int256 direction,
        uint256 sizeBps,
        uint256 m,
        bool zeroForOne
    ) public {
        oracle.setState(
            OracleState({
                price: price,
                sqrtPriceX96: sqrtPriceX96,
                timestamp: timestamp,
                lastMove: LastMove({timestamp: moveTs, direction: direction, sizeBps: sizeBps})
            })
        );
        mockTrigger.setMultiplier(m);

        int256 amount = zeroForOne ? -int256(ETH_IN) : -int256(USDC_IN);
        (uint24 fee,, uint8 reason) = curatedHook.quoteFee(zeroForOne, amount);
        assertGe(fee, 2400);
        assertLe(fee, 6000);
        assertTrue(
            reason == FEE_REASON_BASE || reason == FEE_REASON_SURCHARGED || reason == FEE_REASON_ORACLE_FAILED
                || reason == FEE_REASON_ORACLE_STALE,
            "reason"
        );
        if (reason != FEE_REASON_BASE && reason != FEE_REASON_SURCHARGED) assertEq(fee, 3000, "fallback = base");
        _swapCharged(zeroForOne, amount, fee);
    }

    /// @notice With a valid fresh oracle, the fee is FeeClamp(baseFee, m, maxMultiplierWad, minFee, maxFee) and the
    ///         reported multiplier is m capped at maxMultiplierWad.
    function testFuzz_feeMatchesFeeClampReference(uint256 m, bool zeroForOne) public {
        m = bound(m, 0, 10e18);
        mockTrigger.setMultiplier(m);
        uint256 capped = m > 2e18 ? 2e18 : m;
        uint24 expected = FeeClamp.fee(3000, m, 2e18, 2400, 6000);
        _expectPricing(zeroForOne, expected, capped, capped > 1e18 ? FEE_REASON_SURCHARGED : FEE_REASON_BASE);
    }

    /// @notice Age around the hard max: ≤ 360 s prices normally, > 360 s falls back to ORACLE_STALE.
    function testFuzz_staleness(uint256 age) public {
        age = bound(age, 0, 10_000);
        mockTrigger.setMultiplier(2e18);
        OracleState memory o = oracle.read();
        o.timestamp = NOW - age;
        oracle.setState(o);
        if (age <= 360) _expectPricing(true, 6000, 2e18, FEE_REASON_SURCHARGED);
        else _expectPricing(true, 3000, 1e18, FEE_REASON_ORACLE_STALE);
    }
}
