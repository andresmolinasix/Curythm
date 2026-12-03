// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {LastMove, OracleState, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

import {OracleTypedDataModel} from "./OracleTypedDataModel.sol";

/// @notice G1: updates produced and signed by the Python updater (`keepers/oracle_updater`) from the committed CI hour
///         of Binance data verify on-chain against the EIP-712 proposal (`design/changes/G1-oracle-typed-data.md`).
///         Vectors: `test/fixtures/g1/signed_updates.json` (2-of-3 public test keys, chainId 31337, fixed address).
contract OracleTypedDataTest is Test {
    string internal json;
    OracleTypedDataModel internal oracle;
    uint256 internal n;

    function setUp() public {
        json = vm.readFile("test/fixtures/g1/signed_updates.json");
        n = vm.parseJsonUint(json, ".count");
        address addr = vm.parseJsonAddress(json, ".oracle");
        address[] memory signers = vm.parseJsonAddressArray(json, ".signers");
        vm.chainId(vm.parseJsonUint(json, ".chainId"));
        deployCodeTo(
            "OracleTypedDataModel.sol:OracleTypedDataModel",
            abi.encode(signers, vm.parseJsonUint(json, ".quorum"), uint256(10_000), uint256(1)),
            addr
        );
        oracle = OracleTypedDataModel(addr);
    }

    function _key(uint256 i, string memory field) internal pure returns (string memory) {
        return string.concat(".updates[", vm.toString(i), "].", field);
    }

    function _update(uint256 i) internal view returns (PriceUpdate memory u) {
        u.price = vm.parseJsonUint(json, _key(i, "price"));
        u.sqrtPriceX96 = vm.parseJsonUint(json, _key(i, "sqrtPriceX96"));
        u.timestamp = vm.parseJsonUint(json, _key(i, "timestamp"));
        u.lastMove = LastMove({
            timestamp: vm.parseJsonUint(json, _key(i, "moveTimestamp")),
            direction: vm.parseJsonInt(json, _key(i, "moveDirection")),
            sizeBps: vm.parseJsonUint(json, _key(i, "moveSizeBps"))
        });
    }

    function _sigs(uint256 i) internal view returns (bytes[] memory s) {
        s = new bytes[](2);
        s[0] = vm.parseJsonBytes(json, _key(i, "sig0"));
        s[1] = vm.parseJsonBytes(json, _key(i, "sig1"));
    }

    function test_vectors_present() public view {
        assertGe(n, 10, "too few vectors");
    }

    function test_vectors_digestEqualsPython() public view {
        for (uint256 i; i < n; ++i) {
            assertEq(oracle.hashUpdate(_update(i)), vm.parseJsonBytes32(json, _key(i, "digest")), "digest");
        }
    }

    function test_vectors_replayAcceptedAndStored() public {
        for (uint256 i; i < n; ++i) {
            PriceUpdate memory u = _update(i);
            vm.warp(u.timestamp);
            oracle.update(u, _sigs(i));
            OracleState memory s = oracle.read();
            assertEq(s.price, u.price);
            assertEq(s.sqrtPriceX96, u.sqrtPriceX96);
            assertEq(s.timestamp, u.timestamp);
            assertEq(s.lastMove.timestamp, u.lastMove.timestamp);
            assertEq(s.lastMove.direction, u.lastMove.direction);
            assertEq(s.lastMove.sizeBps, u.lastMove.sizeBps);
        }
    }

    function test_read_returns192Bytes() public {
        PriceUpdate memory u = _update(0);
        vm.warp(u.timestamp);
        oracle.update(u, _sigs(0));
        (bool ok, bytes memory data) = address(oracle).staticcall(abi.encodeCall(IPriceOracle.read, ()));
        assertTrue(ok);
        assertEq(data.length, 192);
    }

    function test_rejects_unsortedSignatures() public {
        PriceUpdate memory u = _update(0);
        bytes[] memory s = _sigs(0);
        (s[0], s[1]) = (s[1], s[0]);
        vm.warp(u.timestamp);
        vm.expectRevert(IPriceOracle.PriceOracle__SignersNotSorted.selector);
        oracle.update(u, s);
    }

    function test_rejects_belowQuorum() public {
        PriceUpdate memory u = _update(0);
        bytes[] memory one = new bytes[](1);
        one[0] = _sigs(0)[0];
        vm.warp(u.timestamp);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__QuorumNotMet.selector, 1, 2));
        oracle.update(u, one);
    }

    function test_rejects_tamperedField() public {
        PriceUpdate memory u = _update(0);
        u.lastMove.sizeBps += 1; // signatures no longer match: recovered signers are strangers
        vm.warp(u.timestamp);
        vm.expectPartialRevert(IPriceOracle.PriceOracle__UnauthorizedSigner.selector);
        oracle.update(u, _sigs(0));
    }

    function test_rejects_replay() public {
        PriceUpdate memory u = _update(1);
        vm.warp(u.timestamp);
        oracle.update(u, _sigs(1));
        vm.expectRevert(
            abi.encodeWithSelector(IPriceOracle.PriceOracle__NonMonotonicTimestamp.selector, u.timestamp, u.timestamp)
        );
        oracle.update(u, _sigs(1));
    }

    function test_rejects_otherChain() public {
        PriceUpdate memory u = _update(0);
        vm.chainId(8453);
        vm.warp(u.timestamp);
        vm.expectPartialRevert(IPriceOracle.PriceOracle__UnauthorizedSigner.selector);
        oracle.update(u, _sigs(0));
    }

    /// @dev Narrow-type range checks happen before hashing, so a full-width value that would alias after packing
    ///      can never be signed and stored.
    function testFuzz_hashUpdate_rejectsOutOfRange(uint256 price, int256 direction, uint256 sizeBps) public {
        PriceUpdate memory u = _update(0);
        vm.assume(price > type(uint128).max || direction < -1 || direction > 1 || sizeBps > type(uint16).max);
        bool badPrice = price > type(uint128).max;
        if (badPrice) u.price = price;
        else if (direction < -1 || direction > 1) u.lastMove.direction = direction;
        else u.lastMove.sizeBps = sizeBps;
        vm.expectRevert(
            badPrice
                ? IPriceOracle.PriceOracle__InvalidPrice.selector
                : IPriceOracle.PriceOracle__InvalidLastMove.selector
        );
        oracle.hashUpdate(u);
    }
}
