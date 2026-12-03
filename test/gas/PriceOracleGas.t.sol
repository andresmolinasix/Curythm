// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {LastMove, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";

import {PriceOracleTestBase} from "../unit/PriceOracleTestBase.sol";
import {GasBudget} from "../utils/GasBudget.sol";
import {CallOutGasBase} from "./CallOutGas.t.sol";

/// @title A1 instance of CallOutGasBase: `read()` in-cap cost, cold, against GasBudget.ORACLE_READ_BUDGET (6k)
/// @dev Worst realistic state: every packed field non-zero (price, sqrtPriceX96, timestamp and a recorded lastMove).
contract PriceOracleCallOutGasTest is CallOutGasBase, PriceOracleTestBase {
    function setUp() public override {
        super.setUp();
        _deploy(3, 2);
        _push(_upd(P0, T0, LastMove({timestamp: T0, direction: -1, sizeBps: 7})));
    }

    /// @notice Same measurement as `test_gas_beforeSwap_oracleRead`, logged for the report.
    function test_gas_beforeSwap_oracleReadLogged() public {
        uint256 used = _measureOracle(address(oracle));
        uint256 inCap = _inCap(used, _measureOracle(address(trivial192)));
        emit log_named_uint("read() caller-side, cold", used);
        emit log_named_uint("read() in-cap, cold", inCap);
        assertLe(inCap, GasBudget.ORACLE_READ_BUDGET);
    }

    function _oracle() internal view override returns (address) {
        return address(oracle);
    }

    function _trigger() internal pure override returns (address) {
        return address(0);
    }

    function _risk() internal pure override returns (address) {
        return address(0);
    }
}

/// @title update() gas by number of signatures N (for A3 and the G1 cost model)
/// @dev Majority quorum (owner, 2026-12-03) means N < M/2 + 1 can't be a quorum of M = 5, so each N is measured on
///      the smallest valid set: N = 1 (1-of-1), 2 (2-of-3, the G1 model), 3 (3-of-5), 4 and 5 (4 and 5 signatures,
///      quorum 3 of 5). Steady state: a previous update exists (non-zero → non-zero stores), the oracle account is
///      cold, the signers' role slots are cold. Logged, not asserted (A3 owns the profile).
contract PriceOracleUpdateGasTest is PriceOracleTestBase {
    function test_gas_update_1of1() public {
        _measure(1, 1, 1);
    }

    function test_gas_update_2of3() public {
        _measure(3, 2, 2);
    }

    function test_gas_update_3of5() public {
        _measure(5, 3, 3);
    }

    function test_gas_update_4sigs_of5() public {
        _measure(5, 3, 4);
    }

    function test_gas_update_5sigs_of5() public {
        _measure(5, 3, 5);
    }

    /// @dev First-ever update (zero → non-zero stores), 2-of-3.
    function test_gas_update_first_2of3() public {
        _deploy(3, 2);
        PriceUpdate memory u = _upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 6}));
        bytes[] memory sigs = _sign(u, 2);
        vm.cool(address(oracle));
        uint256 g = gasleft();
        oracle.update(u, sigs);
        emit log_named_uint("update gas, first update, 2 of 3", g - gasleft());
    }

    function _measure(uint256 m, uint256 q, uint256 n) internal {
        _deploy(m, q);
        _push(_upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 6})));
        vm.warp(T0 + 1);
        PriceUpdate memory u =
            _upd(P0 * 10_012 / 10_000, T0 + 1, LastMove({timestamp: T0 + 1, direction: 1, sizeBps: 12}));
        bytes[] memory sigs = _sign(u, n);
        vm.cool(address(oracle));
        uint256 g = gasleft();
        oracle.update(u, sigs);
        uint256 used = g - gasleft();
        emit log_named_uint(string.concat("update gas, N = ", vm.toString(n), " of M = ", vm.toString(m)), used);
        assertEq(oracle.read().timestamp, T0 + 1);
    }
}
