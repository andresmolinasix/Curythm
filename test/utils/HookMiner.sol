// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

/// @title HookMiner
/// @notice Finds a CREATE2 salt whose resulting address encodes the requested v4 hook permission flags.
/// @dev The pinned v4-periphery commit predates periphery's own HookMiner, so we keep a minimal one here.
library HookMiner {
    error HookMiner__SaltNotFound();

    /// @param deployer Address that will execute CREATE2 (the factory or the test contract).
    /// @param flags Required permission bits (lowest 14 bits of the address).
    /// @param initCode Creation code concatenated with ABI-encoded constructor arguments.
    /// @param maxLoop Upper bound on salts tried.
    function find(address deployer, uint160 flags, bytes memory initCode, uint256 maxLoop)
        internal
        view
        returns (address hookAddress, bytes32 salt)
    {
        flags &= Hooks.ALL_HOOK_MASK;
        bytes32 initCodeHash = keccak256(initCode);
        for (uint256 i; i < maxLoop; ++i) {
            salt = bytes32(i);
            hookAddress = computeAddress(deployer, salt, initCodeHash);
            if (uint160(hookAddress) & Hooks.ALL_HOOK_MASK == flags && hookAddress.code.length == 0) {
                return (hookAddress, salt);
            }
        }
        revert HookMiner__SaltNotFound();
    }

    function computeAddress(address deployer, bytes32 salt, bytes32 initCodeHash) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash)))));
    }
}
