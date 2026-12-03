// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {PriceOracle} from "../../src/PriceOracle.sol";
import {LastMove, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";

/// @dev Shared helpers for the PriceOracle tests: a pool of signer keys, sorted signing, update construction with a
///      matching sqrtPriceX96 (pool orientation, token0 = ETH 18 dec, token1 = USDC 6 dec).
abstract contract PriceOracleTestBase is Test {
    uint256 internal constant P0 = 3_000e18;
    uint256 internal constant T0 = 1_800_000_000;
    uint256 internal constant POOL = 9;

    address internal admin = makeAddr("admin");
    PriceOracle internal oracle;

    /// @dev Keys sorted by address (index 0 = lowest address).
    uint256[] internal keys;
    address[] internal addrs;

    function _initKeys() internal {
        delete keys;
        delete addrs;
        for (uint256 i; i < POOL; ++i) {
            uint256 pk = uint256(keccak256(abi.encode("oracle-signer", i))) % (type(uint128).max) + 1;
            keys.push(pk);
            addrs.push(vm.addr(pk));
        }
        // insertion sort by address
        for (uint256 i = 1; i < POOL; ++i) {
            for (uint256 j = i; j > 0 && addrs[j] < addrs[j - 1]; --j) {
                (addrs[j], addrs[j - 1]) = (addrs[j - 1], addrs[j]);
                (keys[j], keys[j - 1]) = (keys[j - 1], keys[j]);
            }
        }
    }

    /// @dev Deploys with the first `m` keys as signers and quorum `q`, at block time T0.
    function _deploy(uint256 m, uint256 q) internal returns (PriceOracle o) {
        if (keys.length == 0) _initKeys();
        vm.warp(T0);
        address[] memory s = new address[](m);
        for (uint256 i; i < m; ++i) {
            s[i] = addrs[i];
        }
        o = new PriceOracle(admin, s, q);
        oracle = o;
    }

    function _sqrtFor(uint256 price) internal pure returns (uint256) {
        return Math.sqrt(Math.mulDiv(price, 1 << 192, 1e30));
    }

    function _noMove() internal pure returns (LastMove memory) {
        return LastMove({timestamp: 0, direction: 0, sizeBps: 0});
    }

    function _upd(uint256 price, uint256 ts, LastMove memory m) internal pure returns (PriceUpdate memory u) {
        u = PriceUpdate({price: price, sqrtPriceX96: _sqrtFor(price), timestamp: ts, lastMove: m});
    }

    function _upd(uint256 price, uint256 ts) internal pure returns (PriceUpdate memory) {
        return _upd(price, ts, _noMove());
    }

    function _sigOf(uint256 pk, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Signatures of the first `n` signers (ascending by address).
    function _sign(PriceUpdate memory u, uint256 n) internal view returns (bytes[] memory sigs) {
        bytes32 d = oracle.hashUpdate(u);
        sigs = new bytes[](n);
        for (uint256 i; i < n; ++i) {
            sigs[i] = _sigOf(keys[i], d);
        }
    }

    /// @dev Signs with exactly `quorum()` signers and posts.
    function _push(PriceUpdate memory u) internal {
        oracle.update(u, _sign(u, oracle.quorum()));
    }

    /// @dev The stored price after an accepted first update at T0.
    function _seed() internal {
        _push(_upd(P0, T0));
    }
}
