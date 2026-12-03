// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console} from "forge-std/Script.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {PriceOracle} from "../src/PriceOracle.sol";
import {LastMove, PriceUpdate} from "../src/interfaces/CuratedTypes.sol";

/// @title OracleGasProfile — real transaction gas of PriceOracle.update on a local Anvil node (A3, design/gas.md)
/// @notice Manual step, not run by CI. Deploys three oracles (1-of-1, 2-of-3, 3-of-5) and sends, as real
///         transactions: first, signal, deviation and heartbeat pushes, plus 4 and 5 signatures on the 3-of-5 oracle.
///         The receipts' `gasUsed` (21k intrinsic + calldata + execution, EIP-7623 floor included) are read from
///         `broadcast/OracleGasProfile.s.sol/31337/run-latest.json` (git-ignored). Run (design/gas.md, "Reproduce"):
///           anvil --hardfork osaka
///           forge script script/OracleGasProfile.s.sol --rpc-url http://127.0.0.1:8545 --broadcast \
///             --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
///         The key is Anvil's public account #0. Signer keys are derived deterministically below (test-only keys).
///         Timestamps start 40 s before the simulation's block time, so the broadcast must reach Anvil within
///         about 20 s (maxUpdateAge = 60 s).
contract OracleGasProfile is Script {
    uint256 internal constant P0 = 3_000e18;
    uint256 internal constant POOL = 5;

    uint256[] internal keys;
    address[] internal addrs;

    function run() external {
        _initKeys();
        uint256 t = block.timestamp - 40;

        vm.startBroadcast();
        _profile(1, 1, t, false);
        _profile(3, 2, t, false);
        _profile(5, 3, t, true);
        vm.stopBroadcast();
    }

    /// @dev Transaction order per oracle (matches the table in design/gas.md): deploy, first, signal, deviation,
    ///      heartbeat; then, if `extra`, deviation with quorum + 1 and quorum + 2 signatures.
    function _profile(uint256 m, uint256 q, uint256 t, bool extra) internal {
        address[] memory s = new address[](m);
        for (uint256 i; i < m; ++i) {
            s[i] = addrs[i];
        }
        PriceOracle o = new PriceOracle(msg.sender, s, q);
        LastMove memory m0 = LastMove({timestamp: t, direction: 1, sizeBps: 6});
        _send(o, _upd(P0, t, m0), q, "first");
        LastMove memory m1 = LastMove({timestamp: t + 1, direction: -1, sizeBps: 8});
        _send(o, _upd(P0 * 9_992 / 10_000, t + 1, m1), q, "signal");
        _send(o, _upd(P0 * 10_004 / 10_000, t + 2, m1), q, "deviation");
        _send(o, _upd(P0 * 10_004 / 10_000, t + 3, m1), q, "heartbeat (same price)");
        if (extra) {
            _send(o, _upd(P0 * 10_016 / 10_000, t + 4, m1), q + 1, "deviation, quorum + 1 signatures");
            _send(o, _upd(P0 * 10_028 / 10_000, t + 5, m1), q + 2, "deviation, quorum + 2 signatures");
        }
    }

    function _send(PriceOracle o, PriceUpdate memory u, uint256 n, string memory label) internal {
        bytes32 d = o.hashUpdate(u);
        bytes[] memory sigs = new bytes[](n);
        for (uint256 i; i < n; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], d);
            sigs[i] = abi.encodePacked(r, s, v);
        }
        o.update(u, sigs);
        console.log(label, n);
    }

    function _upd(uint256 price, uint256 ts, LastMove memory m) internal pure returns (PriceUpdate memory) {
        return PriceUpdate({
            price: price, sqrtPriceX96: Math.sqrt(Math.mulDiv(price, 1 << 192, 1e30)), timestamp: ts, lastMove: m
        });
    }

    /// @dev Same derivation scheme as test/unit/PriceOracleTestBase.sol (pool of 5 here), sorted by address.
    function _initKeys() internal {
        for (uint256 i; i < POOL; ++i) {
            uint256 pk = uint256(keccak256(abi.encode("oracle-signer", i))) % (type(uint128).max) + 1;
            keys.push(pk);
            addrs.push(vm.addr(pk));
        }
        for (uint256 i = 1; i < POOL; ++i) {
            for (uint256 j = i; j > 0 && addrs[j] < addrs[j - 1]; --j) {
                (addrs[j], addrs[j - 1]) = (addrs[j - 1], addrs[j]);
                (keys[j], keys[j - 1]) = (keys[j - 1], keys[j]);
            }
        }
    }
}
