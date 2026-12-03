// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Vm} from "forge-std/Vm.sol";

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskUpdate} from "../../src/interfaces/CuratedTypes.sol";

import {AfterSwapTestBase} from "../unit/CuratedHook.afterSwap.t.sol";

/// @notice D4 fuzz: no RiskEngine payload can make a swap revert; the hook's events always match the test's own
///         statement of the validity bounds (valid → hedge / range events iff their flags; invalid → RISK_FAILED only).
contract CuratedHookAfterSwapFuzzTest is AfterSwapTestBase {
    function setUp() public {
        _setUpAfterSwap();
    }

    /// @notice Any 192-byte RiskUpdate (six full-width fields, any flag bits), both directions.
    function testFuzz_anyRiskUpdate_neverReverts(RiskUpdate memory u, bool zeroForOne) public {
        _check(u, zeroForOne);
    }

    /// @notice The same, with each field drawn from its boundary set: ±int256.max/2 and one beyond, int256.min/max,
    ///         MIN_TICK / MAX_TICK and one beyond, tickLower == tickUpper, reversed ranges.
    function testFuzz_riskUpdateBoundaries(
        uint8 dSel,
        uint8 hSel,
        uint8 lSel,
        uint8 uSel,
        uint256 band,
        uint8 flags,
        bool zeroForOne
    ) public {
        RiskUpdate memory u = RiskUpdate({
            deltaBook: _signedEdge(dSel),
            hedgePosition: _signedEdge(hSel),
            band: band,
            tickLower: _tickEdge(lSel),
            tickUpper: _tickEdge(uSel),
            flags: flags % 4
        });
        _check(u, zeroForOne);
    }

    function _check(RiskUpdate memory u, bool zeroForOne) internal {
        mockRisk.setNextUpdate(u);
        (,, int24 tickAfter) = _peekSwap(zeroForOne);
        (Vm.Log[] memory logs,) = _swapLogs(zeroForOne);
        bool valid = _expectValid(u);
        assertEq(harness.validRiskUpdate(u), valid, "hook predicate = test predicate");
        _assertRiskEvents(logs, u, valid, tickAfter);
    }

    function _signedEdge(uint8 sel) internal pure returns (int256) {
        int256[8] memory v = [HALF, HALF + 1, -HALF, -HALF - 1, type(int256).max, type(int256).min, int256(0), 3e18];
        return v[sel % 8];
    }

    function _tickEdge(uint8 sel) internal pure returns (int256) {
        int256 minT = TickMath.MIN_TICK;
        int256 maxT = TickMath.MAX_TICK;
        int256[8] memory v = [minT, minT - 1, maxT, maxT + 1, int256(TL), int256(TU), int256(0), type(int256).min];
        return v[sel % 8];
    }
}
