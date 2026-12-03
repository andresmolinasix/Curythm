// SPDX-License-Identifier: MIT
// Artifact anchor — NOT a test and contains no logic.
//
// v4-core's PoolManager pins `pragma solidity 0.8.26;` exactly, so a 0.8.39 file cannot import it.
// Importing it here makes Foundry compile it (with the v4-core settings from foundry.toml) and
// emit `out/PoolManager.sol/PoolManager.json`. Tests stay on 0.8.39 and deploy it with
// `deployCode("PoolManager.sol:PoolManager", abi.encode(owner))`.
pragma solidity 0.8.26;

import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";

/// @dev Marker so the file has a definition (avoids an empty-AST warning on some platforms).
abstract contract PoolManagerArtifact {}
