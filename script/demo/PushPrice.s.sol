// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console} from "forge-std/Script.sol";

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {PriceOracle} from "../../src/PriceOracle.sol";
import {LastMove, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";

/// @title PushPrice — DEMO ONLY: signs and sends one PriceOracle update at a given tick
/// @notice Signs with the latest block's timestamp and sends at once, so the update is seconds old when mined
///         (maxUpdateAge 60 s). Used for the first price after DeployDemo and to keep the oracle fresh (the hook
///         treats a price older than 360 s as stale). Any funded account can send it (the keeper by default).
///
///         Env: ORACLE (address), PRICE_TICK (int, e.g. -195600 ≈ 3,203.50 USDC/ETH), ORACLE_SIGNER_KEY_A/B/C.
///         Optional: MOVE_BPS + MOVE_START (lastMove, default none).
///         Run: forge script script/demo/PushPrice.s.sol --rpc-url $RPC --broadcast --private-key $OPERATOR_KEEPER_KEY
contract PushPrice is Script {
    function run() external {
        PriceOracle oracle = PriceOracle(vm.envAddress("ORACLE"));
        int24 tick = int24(vm.envInt("PRICE_TICK"));
        uint256[3] memory keys =
            [vm.envUint("ORACLE_SIGNER_KEY_A"), vm.envUint("ORACLE_SIGNER_KEY_B"), vm.envUint("ORACLE_SIGNER_KEY_C")];

        uint160 sqrtP = TickMath.getSqrtPriceAtTick(tick);
        PriceUpdate memory u = PriceUpdate({
            price: LPMath.priceWadFromSqrtPriceX96(sqrtP),
            sqrtPriceX96: sqrtP,
            timestamp: block.timestamp,
            lastMove: LastMove(0, 0, 0)
        });
        bytes[] memory sigs = sign(oracle, u, keys);

        vm.startBroadcast();
        oracle.update(u, sigs);
        vm.stopBroadcast();
        console.log("pushed price (1e18):", u.price);
    }

    /// @dev The two signers with the lowest addresses sign, sorted by address (PriceOracle quorum 2).
    function sign(PriceOracle oracle, PriceUpdate memory u, uint256[3] memory keys)
        internal
        view
        returns (bytes[] memory sigs)
    {
        bytes32 digest = oracle.hashUpdate(u);
        for (uint256 i; i < 3; ++i) {
            for (uint256 j = i + 1; j < 3; ++j) {
                if (vm.addr(keys[j]) < vm.addr(keys[i])) (keys[i], keys[j]) = (keys[j], keys[i]);
            }
        }
        sigs = new bytes[](2);
        for (uint256 i; i < 2; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }
    }
}
