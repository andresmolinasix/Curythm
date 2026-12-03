// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {
    ORACLE_READ_RETURN_LENGTH,
    OracleState,
    RISK_RECORD_RETURN_LENGTH,
    RiskUpdate,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";

/// @dev External wrapper so tests can call the internal library with a chosen gas limit.
contract SafeCallHarness {
    function staticcallExact(address target, uint256 gasCap, bytes memory data, uint256 len)
        external
        view
        returns (bool ok, bytes memory ret)
    {
        return SafeCall.staticcallExact(target, gasCap, data, len);
    }

    function callExact(address target, uint256 gasCap, bytes memory data, uint256 len)
        external
        returns (bool ok, bytes memory ret)
    {
        return SafeCall.callExact(target, gasCap, data, len);
    }

    /// @dev The naive pattern the library replaces: copies ALL return data.
    function naiveStaticcall(address target, uint256 gasCap, bytes memory data)
        external
        view
        returns (bool ok, uint256 len)
    {
        bytes memory ret;
        (ok, ret) = target.staticcall{gas: gasCap}(data);
        len = ret.length;
    }

    function requiredGas(uint256 gasCap) external pure returns (uint256) {
        return SafeCall.requiredGas(gasCap);
    }
}

/// @dev Returns the gas it received, to prove the full cap is forwarded.
contract GasProbe {
    function probe() external view returns (uint256) {
        return gasleft();
    }
}

contract SafeCallTest is Test {
    uint256 internal constant CAP = 50_000;
    /// @dev RiskEngine mock writes storage, so it needs a larger cap than the view calls.
    uint256 internal constant RISK_CAP = 300_000;

    SafeCallHarness internal h;
    MockPriceOracle internal oracle;
    MockRiskEngine internal risk;
    bytes internal readData;

    function setUp() public {
        vm.warp(1_800_000_000);
        h = new SafeCallHarness();
        oracle = new MockPriceOracle();
        risk = new MockRiskEngine();
        oracle.setPrice(3000e18, block.timestamp);
        oracle.setSqrtPrice(4_339_505_179_874_779_489_431_521); // ≈ 3000 USDC/ETH in pool orientation
        readData = abi.encodeCall(IPriceOracle.read, ());
    }

    // ------------------------------------------------------------------ named behaviour tests
    // One test per branch of SafeCall's assembly, for each entry point. These names are listed in
    // .github/coverage-assembly-allowlist.txt; the coverage gate fails if any of them is missing.

    function test_staticcallExact_normal_copiesExactBytes() public view {
        (bool ok, bytes memory ret) = h.staticcallExact(address(oracle), CAP, readData, ORACLE_READ_RETURN_LENGTH);
        assertTrue(ok);
        assertEq(ret.length, ORACLE_READ_RETURN_LENGTH);
        OracleState memory s = abi.decode(ret, (OracleState));
        assertEq(s.price, 3000e18);
        assertEq(s.sqrtPriceX96, 4_339_505_179_874_779_489_431_521);
    }

    function test_staticcallExact_revert() public {
        _assertStaticFails(FailureModes.Mode.Revert);
    }

    function test_staticcallExact_revertEmpty() public {
        _assertStaticFails(FailureModes.Mode.RevertEmpty);
    }

    function test_staticcallExact_emptyReturn() public {
        _assertStaticFails(FailureModes.Mode.EmptyReturn);
    }

    function test_staticcallExact_shortReturn() public {
        _assertStaticFails(FailureModes.Mode.ShortReturn);
    }

    function test_staticcallExact_longReturn() public {
        _assertStaticFails(FailureModes.Mode.LongReturn);
    }

    function test_staticcallExact_returnBomb() public {
        _assertStaticFails(FailureModes.Mode.ReturnBomb);
    }

    function test_staticcallExact_outOfGas() public {
        _assertStaticFails(FailureModes.Mode.BurnGas);
    }

    function test_staticcallExact_noCode() public {
        (bool ok, bytes memory ret) = h.staticcallExact(makeAddr("eoa"), CAP, readData, ORACLE_READ_RETURN_LENGTH);
        assertFalse(ok);
        assertEq(ret.length, 0);
    }

    function test_callExact_normal_copiesExactBytes() public {
        SwapRecord memory r;
        r.flagged = true;
        (bool ok, bytes memory ret) = h.callExact(address(risk), RISK_CAP, _recordData(r), RISK_RECORD_RETURN_LENGTH);
        assertTrue(ok);
        assertEq(ret.length, RISK_RECORD_RETURN_LENGTH);
        abi.decode(ret, (RiskUpdate));
        assertEq(risk.riskState().flaggedSwapCount, 1, "state changed through call");
    }

    function test_callExact_revert() public {
        _assertCallFails(FailureModes.Mode.Revert);
    }

    function test_callExact_revertEmpty() public {
        _assertCallFails(FailureModes.Mode.RevertEmpty);
    }

    function test_callExact_emptyReturn() public {
        _assertCallFails(FailureModes.Mode.EmptyReturn);
    }

    function test_callExact_shortReturn() public {
        _assertCallFails(FailureModes.Mode.ShortReturn);
    }

    function test_callExact_longReturn() public {
        _assertCallFails(FailureModes.Mode.LongReturn);
    }

    function test_callExact_returnBomb() public {
        _assertCallFails(FailureModes.Mode.ReturnBomb);
    }

    function test_callExact_outOfGas() public {
        _assertCallFails(FailureModes.Mode.BurnGas);
    }

    function test_callExact_noCode() public {
        SwapRecord memory r;
        (bool ok, bytes memory ret) = h.callExact(makeAddr("eoa"), RISK_CAP, _recordData(r), RISK_RECORD_RETURN_LENGTH);
        assertFalse(ok);
        assertEq(ret.length, 0);
    }

    // ------------------------------------------------------------------ properties

    function test_returnBomb_boundedGas_vsNaive() public {
        oracle.setMode(FailureModes.Mode.ReturnBomb);

        uint256 g0 = gasleft();
        h.staticcallExact(address(oracle), CAP, readData, ORACLE_READ_RETURN_LENGTH);
        uint256 safeCost = g0 - gasleft();

        g0 = gasleft();
        (, uint256 naiveLen) = h.naiveStaticcall(address(oracle), CAP, readData);
        uint256 naiveCost = g0 - gasleft();

        assertEq(naiveLen, 64 * 1024, "naive call copied the whole bomb");
        assertLt(safeCost, CAP + 20_000, "safe call: callee cap + small overhead");
        assertGt(naiveCost, safeCost + 10_000, "naive call pays to copy and hold the payload");
    }

    function test_gas_safeCall_forwardsTheFullCap() public {
        GasProbe probe = new GasProbe();
        (bool ok, bytes memory ret) = h.staticcallExact(address(probe), CAP, abi.encodeCall(GasProbe.probe, ()), 32);
        assertTrue(ok);
        uint256 received = abi.decode(ret, (uint256));
        assertGt(received, CAP - 200, "callee got (almost) the whole cap");
        assertLe(received, CAP);
    }

    function test_staticcallExact_insufficientGas_reverts() public {
        uint256 required = h.requiredGas(CAP);
        vm.expectPartialRevert(SafeCall.SafeCall__InsufficientGas.selector);
        h.staticcallExact{gas: required - 1_000}(address(oracle), CAP, readData, ORACLE_READ_RETURN_LENGTH);
    }

    function test_callExact_insufficientGas_reverts() public {
        SwapRecord memory r;
        uint256 required = h.requiredGas(CAP);
        vm.expectPartialRevert(SafeCall.SafeCall__InsufficientGas.selector);
        h.callExact{gas: required - 1_000}(
            address(risk), CAP, abi.encodeCall(IRiskEngine.recordSwap, (r)), RISK_RECORD_RETURN_LENGTH
        );
    }

    function testFuzz_wrongExpectedLength_isNotOk(uint256 expected) public view {
        expected = bound(expected, 0, 4096);
        vm.assume(expected != ORACLE_READ_RETURN_LENGTH);
        (bool ok, bytes memory ret) = h.staticcallExact(address(oracle), CAP, readData, expected);
        assertFalse(ok);
        assertEq(ret.length, 0);
    }

    function test_requiredGas_formula() public view {
        assertEq(h.requiredGas(63_000), 64_000 + SafeCall.CALL_OVERHEAD);
    }

    // ------------------------------------------------------------------ helpers

    function _assertStaticFails(FailureModes.Mode m) internal {
        oracle.setMode(m);
        (bool ok, bytes memory ret) = h.staticcallExact(address(oracle), CAP, readData, ORACLE_READ_RETURN_LENGTH);
        assertFalse(ok, "not ok");
        assertEq(ret.length, 0, "nothing copied");
    }

    function _assertCallFails(FailureModes.Mode m) internal {
        risk.setMode(m);
        SwapRecord memory r;
        (bool ok, bytes memory ret) = h.callExact(address(risk), RISK_CAP, _recordData(r), RISK_RECORD_RETURN_LENGTH);
        assertFalse(ok, "not ok");
        assertEq(ret.length, 0, "nothing copied");
    }

    function _recordData(SwapRecord memory r) internal pure returns (bytes memory) {
        return abi.encodeCall(IRiskEngine.recordSwap, (r));
    }
}
