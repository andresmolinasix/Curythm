// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {LastMove, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

import {PriceOracleTestBase} from "../unit/PriceOracleTestBase.sol";
import {GasBudget} from "../utils/GasBudget.sol";

/// @title A3 — gas profile of PriceOracle.update and read (design/gas.md)
/// @notice Gas of `update()` per push type (first, signal, deviation, heartbeat, recovery) and per number of signatures
///         N, with the calldata profile (bytes, zero bytes, standard calldata gas) and the EIP-7623 floor
///         (21,000 + 10 × tokens, tokens = zero + 4 × non-zero), asserted not to bind.
///         These in-test numbers are the regression guard: each is asserted at ≤ the A3 baseline + 10%. Real receipts
///         come from `script/OracleGasProfile.s.sol` on Anvil (design/gas.md).
/// @dev forge runs with `isolate = true`, so the `gasleft` difference around `oracle.update` is a whole isolated
///      transaction: 21k intrinsic + calldata + execution, plus a harness overhead of about 3.5–4k over the real
///      receipt (design/gas.md compares both). The oracle account is cooled before each measurement.
contract PriceOracleGasProfileTest is PriceOracleTestBase {
    /// @dev Baselines: the in-test (isolated-transaction) numbers measured in A3, optimizer on, osaka and prague alike
    ///      (design/gas.md §3). A regression > 10% fails the test.
    uint256 internal constant BASE_FIRST_2OF3 = 94_788;
    uint256 internal constant BASE_SIGNAL_2OF3 = 61_119;
    uint256 internal constant BASE_DEVIATION_2OF3 = 61_218;
    uint256 internal constant BASE_HEARTBEAT_2OF3 = 58_430;
    uint256 internal constant BASE_RECOVERY_2OF3 = 61_206;
    uint256 internal constant BASE_PER_EXTRA_SIG = 7_700;
    uint256 internal constant BASE_N1 = 53_527;

    uint256 internal constant TOLERANCE_PCT = 10;

    // ------------------------------------------------------------------ push types (2-of-3, the G1 model)

    function test_gas_update_first() public {
        _deploy(3, 2);
        uint256 used = _measured(_upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 6})), 2, "first");
        _guard(used, BASE_FIRST_2OF3);
    }

    /// @dev New move: price and the whole lastMove change.
    function test_gas_update_signal() public {
        _steadyState(3, 2);
        uint256 used = _measured(
            _upd(P0 * 10_008 / 10_000, T0 + 1, LastMove({timestamp: T0 + 1, direction: 1, sizeBps: 8})), 2, "signal"
        );
        _guard(used, BASE_SIGNAL_2OF3);
    }

    /// @dev > 10 bps deviation, lastMove carried unchanged.
    function test_gas_update_deviation() public {
        _steadyState(3, 2);
        uint256 used = _measured(_upd(P0 * 10_012 / 10_000, T0 + 1, _move0()), 2, "deviation");
        _guard(used, BASE_DEVIATION_2OF3);
    }

    /// @dev 300 s heartbeat at an unchanged price: the sqrtPriceX96 slot is rewritten with the same value.
    function test_gas_update_heartbeat() public {
        _steadyState(3, 2);
        vm.warp(T0 + 300);
        uint256 used = _measured(_upd(P0, T0 + 300, _move0()), 2, "heartbeat (same price)");
        _guard(used, BASE_HEARTBEAT_2OF3);
    }

    /// @dev Recovery path: a 30% crash admitted 570 s after the last accepted update.
    function test_gas_update_recovery() public {
        _steadyState(3, 2);
        vm.warp(T0 + 570);
        uint256 used = _measured(_upd(P0 * 7_000 / 10_000, T0 + 570, _move0()), 2, "recovery (30% at 570 s)");
        _guard(used, BASE_RECOVERY_2OF3);
    }

    // ------------------------------------------------------------------ per N (deviation push, smallest valid set)

    function test_gas_update_n1() public {
        _guard(_perN(1, 1, 1), BASE_N1);
    }

    function test_gas_update_n2() public {
        _guard(_perN(3, 2, 2), BASE_N1 + BASE_PER_EXTRA_SIG);
    }

    function test_gas_update_n3() public {
        _guard(_perN(5, 3, 3), BASE_N1 + 2 * BASE_PER_EXTRA_SIG);
    }

    function test_gas_update_n4() public {
        _guard(_perN(5, 3, 4), BASE_N1 + 3 * BASE_PER_EXTRA_SIG);
    }

    function test_gas_update_n5() public {
        _guard(_perN(5, 3, 5), BASE_N1 + 4 * BASE_PER_EXTRA_SIG);
    }

    // ------------------------------------------------------------------ read

    /// @notice read() cold and warm inside ONE transaction (forge isolates each top-level call, so two calls from the
    ///         test would both be cold). Warm applies only when the same transaction touched the oracle before, e.g. a
    ///         bundle that posts an update and then swaps, or a router doing several swaps.
    function test_gas_read_coldAndWarm() public {
        _steadyState(3, 2);
        ReadTwice r = new ReadTwice();
        vm.cool(address(oracle));
        (uint256 cold, uint256 warm) = r.run(oracle);
        emit log_named_uint("read() from a contract, cold (high-level call, incl. decode)", cold);
        emit log_named_uint("read() from a contract, warm (same transaction)", warm);
        assertLt(warm, cold);
        assertLe(cold - warm, 2_600 + 2 * 2_100, "cold - warm = account + two slots");
    }

    // ------------------------------------------------------------------ helpers

    function _move0() internal pure returns (LastMove memory) {
        return LastMove({timestamp: T0, direction: 1, sizeBps: 6});
    }

    /// @dev Deploy and post a first update with a recorded move, so later stores are non-zero → non-zero.
    function _steadyState(uint256 m, uint256 q) internal {
        _deploy(m, q);
        _push(_upd(P0, T0, _move0()));
        vm.warp(T0 + 1);
    }

    function _perN(uint256 m, uint256 q, uint256 n) internal returns (uint256) {
        _steadyState(m, q);
        return _measured(
            _upd(P0 * 10_012 / 10_000, T0 + 1, _move0()),
            n,
            string.concat("deviation, N = ", vm.toString(n), " of M = ", vm.toString(m))
        );
    }

    function _measured(PriceUpdate memory u, uint256 n, string memory label) internal returns (uint256 used) {
        bytes[] memory sigs = _sign(u, n);
        bytes memory data = abi.encodeCall(IPriceOracle.update, (u, sigs));
        vm.cool(address(oracle));
        uint256 g = gasleft();
        oracle.update(u, sigs);
        used = g - gasleft();

        (uint256 zeros, uint256 nonZeros) = _bytesProfile(data);
        uint256 calldataGas = 4 * zeros + 16 * nonZeros;
        uint256 floorGas = 21_000 + 10 * (zeros + 4 * nonZeros);

        emit log_string(label);
        emit log_named_uint("  isolated tx gas (21k + calldata + execution + harness)", used);
        emit log_named_uint("  calldata bytes", data.length);
        emit log_named_uint("  calldata zero bytes", zeros);
        emit log_named_uint("  calldata gas (standard, in the above)", calldataGas);
        emit log_named_uint("  EIP-7623 floor (21k + 10 x tokens)", floorGas);
        emit log_named_bytes("  calldata", data); // input for the L1 data-fee estimate (design/gas.md)
        assertGt(used, floorGas, "EIP-7623 floor binds");
    }

    function _bytesProfile(bytes memory data) internal pure returns (uint256 zeros, uint256 nonZeros) {
        for (uint256 i; i < data.length; ++i) {
            if (data[i] == 0) ++zeros;
            else ++nonZeros;
        }
    }

    function _guard(uint256 used, uint256 baseline) internal pure {
        assertLe(used, baseline * (100 + TOLERANCE_PCT) / 100, "update() gas regressed > 10% vs the A3 baseline");
    }
}

/// @dev Calls read() twice in one transaction.
contract ReadTwice {
    function run(IPriceOracle o) external view returns (uint256 cold, uint256 warm) {
        uint256 g = gasleft();
        o.read();
        cold = g - gasleft();
        g = gasleft();
        o.read();
        warm = g - gasleft();
    }
}
