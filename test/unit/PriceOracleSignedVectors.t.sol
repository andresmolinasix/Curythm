// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {PriceOracle} from "../../src/PriceOracle.sol";
import {LastMove, OracleState, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";

/// @title Python-signed vectors from lane G (G1): `test/fixtures/g1/signed_updates.json`
/// @notice For every update: the on-chain `hashUpdate` equals the digest the Python updater computed, and the update
///         with its two Python signatures is accepted in sequence (block time warped to each update's timestamp).
/// @dev Schema (G1): top level `chainId` (31337), `oracle` (0x…0C1A11), `quorum` (2), `signers` (3 addresses), `count`;
///      `updates[]` with `price` and `sqrtPriceX96` as decimal strings, `timestamp`, `moveTimestamp`,
///      `moveDirection`, `moveSizeBps`, `digest`, `sig0`, `sig1`, `reason` (first | signal | deviation | heartbeat).
///      The vectors are bound to the EIP-712 domain, so the oracle is deployed at the fixture's address and chain.
///      PENDING until G1 merges: skipped while the file is absent.
contract PriceOracleSignedVectorsTest is Test {
    string internal constant PATH = "test/fixtures/g1/signed_updates.json";

    function test_g1SignedVectors_verifyAndApplyInSequence() public {
        if (!vm.exists(PATH)) vm.skip(true);
        string memory json = vm.readFile(PATH);

        vm.chainId(vm.parseJsonUint(json, ".chainId"));
        address at = vm.parseJsonAddress(json, ".oracle");
        address[] memory signers = vm.parseJsonAddressArray(json, ".signers");
        uint256 q = vm.parseJsonUint(json, ".quorum");
        deployCodeTo("PriceOracle.sol:PriceOracle", abi.encode(makeAddr("admin"), signers, q), at);
        PriceOracle oracle = PriceOracle(at);

        uint256 count = vm.parseJsonUint(json, ".count");
        assertGt(count, 0);
        for (uint256 i; i < count; ++i) {
            string memory k = string.concat(".updates[", vm.toString(i), "]");
            PriceUpdate memory u = PriceUpdate({
                price: vm.parseUint(vm.parseJsonString(json, string.concat(k, ".price"))),
                sqrtPriceX96: vm.parseUint(vm.parseJsonString(json, string.concat(k, ".sqrtPriceX96"))),
                timestamp: vm.parseJsonUint(json, string.concat(k, ".timestamp")),
                lastMove: LastMove({
                    timestamp: vm.parseJsonUint(json, string.concat(k, ".moveTimestamp")),
                    direction: vm.parseJsonInt(json, string.concat(k, ".moveDirection")),
                    sizeBps: vm.parseJsonUint(json, string.concat(k, ".moveSizeBps"))
                })
            });
            assertEq(
                oracle.hashUpdate(u),
                vm.parseJsonBytes32(json, string.concat(k, ".digest")),
                string.concat("digest mismatch at ", k)
            );
            bytes[] memory sigs = new bytes[](2);
            sigs[0] = vm.parseJsonBytes(json, string.concat(k, ".sig0"));
            sigs[1] = vm.parseJsonBytes(json, string.concat(k, ".sig1"));
            vm.warp(u.timestamp);
            oracle.update(u, sigs);
            OracleState memory s = oracle.read();
            assertEq(s.price, u.price);
            assertEq(s.timestamp, u.timestamp);
            assertEq(s.lastMove.timestamp, u.lastMove.timestamp);
        }
    }
}
