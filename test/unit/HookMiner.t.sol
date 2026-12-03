// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {NoOpV1Hook, V1_FLAGS} from "../mocks/NoOpV1Hook.sol";
import {HookMiner} from "../utils/HookMiner.sol";

/// @notice HookMiner yields addresses that carry exactly the v1 permission flags (ARCHITECTURE §4) and no others,
///         and BaseHook refuses to deploy at an address whose flags differ from its declared permissions.
contract HookMinerTest is Test {
    uint256 internal constant MAX_LOOP = 300_000; // expected tries for 14 fixed bits: 2^14 = 16,384

    IPoolManager internal manager;

    function setUp() public {
        manager = IPoolManager(deployCode("PoolManager.sol:PoolManager", abi.encode(address(this))));
    }

    // ---------------------------------------------------------------------------------------------
    // Exact flag set
    // ---------------------------------------------------------------------------------------------

    function test_minedHookHasExactlyV1Flags() public {
        (address expected, bytes32 salt) = HookMiner.find(address(this), V1_FLAGS, _initCode(), MAX_LOOP);
        NoOpV1Hook hook = new NoOpV1Hook{salt: salt}(manager);
        assertEq(address(hook), expected, "deployed at mined address");

        _assertExactlyV1Flags(address(hook));
    }

    /// forge-config: default.fuzz.runs = 32
    /// forge-config: ci.fuzz.runs = 128
    function testFuzz_minedAddressHasExactlyV1Flags(address deployer, address poolManagerArg) public view {
        bytes memory initCode = abi.encodePacked(type(NoOpV1Hook).creationCode, abi.encode(poolManagerArg));
        (address mined, bytes32 salt) = HookMiner.find(deployer, V1_FLAGS, initCode, MAX_LOOP);

        assertEq(mined, vm.computeCreate2Address(salt, keccak256(initCode), deployer), "CREATE2 address");
        _assertExactlyV1Flags(mined);
    }

    // ---------------------------------------------------------------------------------------------
    // BaseHook rejects addresses whose flags differ from getHookPermissions()
    // ---------------------------------------------------------------------------------------------

    function test_deployRevertsWithExtraFlag() public {
        _expectDeployRevert(V1_FLAGS | Hooks.AFTER_ADD_LIQUIDITY_FLAG);
    }

    function test_deployRevertsWithMissingFlag() public {
        _expectDeployRevert(V1_FLAGS & ~Hooks.AFTER_SWAP_FLAG);
    }

    function test_deployRevertsWithReturnDeltaFlag() public {
        // v1 forbids return-delta callbacks (ARCHITECTURE §4 "Not in v1").
        _expectDeployRevert(V1_FLAGS | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG);
    }

    // ---------------------------------------------------------------------------------------------
    // Miner edge cases
    // ---------------------------------------------------------------------------------------------

    function test_revertsWhenNoSaltFound() public {
        vm.expectRevert(HookMiner.HookMiner__SaltNotFound.selector);
        this.mine(address(this), V1_FLAGS, _initCode(), 0);
    }

    function test_ignoresBitsAboveHookMask() public view {
        (address mined,) = HookMiner.find(address(this), V1_FLAGS | (uint160(1) << 20), _initCode(), MAX_LOOP);
        _assertExactlyV1Flags(mined);
    }

    function test_skipsOccupiedAddress() public {
        (address first, bytes32 salt) = HookMiner.find(address(this), V1_FLAGS, _initCode(), MAX_LOOP);
        new NoOpV1Hook{salt: salt}(manager);

        (address second, bytes32 salt2) = HookMiner.find(address(this), V1_FLAGS, _initCode(), MAX_LOOP);
        assertTrue(second != first, "occupied address skipped");
        assertGt(uint256(salt2), uint256(salt), "search continued past the used salt");
        _assertExactlyV1Flags(second);
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    function mine(address deployer, uint160 flags, bytes memory initCode, uint256 maxLoop)
        external
        view
        returns (address, bytes32)
    {
        return HookMiner.find(deployer, flags, initCode, maxLoop);
    }

    function _initCode() internal view returns (bytes memory) {
        return abi.encodePacked(type(NoOpV1Hook).creationCode, abi.encode(manager));
    }

    function _expectDeployRevert(uint160 flags) internal {
        (address target, bytes32 salt) = HookMiner.find(address(this), flags, _initCode(), MAX_LOOP);
        vm.expectRevert(abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, target));
        new NoOpV1Hook{salt: salt}(manager);
    }

    function _assertExactlyV1Flags(address a) internal pure {
        assertEq(uint160(a) & Hooks.ALL_HOOK_MASK, V1_FLAGS, "low 14 bits == V1_FLAGS");

        IHooks h = IHooks(a);
        // The six v1 flags are set...
        assertTrue(Hooks.hasPermission(h, Hooks.BEFORE_INITIALIZE_FLAG), "beforeInitialize");
        assertTrue(Hooks.hasPermission(h, Hooks.AFTER_INITIALIZE_FLAG), "afterInitialize");
        assertTrue(Hooks.hasPermission(h, Hooks.BEFORE_ADD_LIQUIDITY_FLAG), "beforeAddLiquidity");
        assertTrue(Hooks.hasPermission(h, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG), "beforeRemoveLiquidity");
        assertTrue(Hooks.hasPermission(h, Hooks.BEFORE_SWAP_FLAG), "beforeSwap");
        assertTrue(Hooks.hasPermission(h, Hooks.AFTER_SWAP_FLAG), "afterSwap");
        // ...and the other eight are not.
        assertFalse(Hooks.hasPermission(h, Hooks.AFTER_ADD_LIQUIDITY_FLAG), "afterAddLiquidity");
        assertFalse(Hooks.hasPermission(h, Hooks.AFTER_REMOVE_LIQUIDITY_FLAG), "afterRemoveLiquidity");
        assertFalse(Hooks.hasPermission(h, Hooks.BEFORE_DONATE_FLAG), "beforeDonate");
        assertFalse(Hooks.hasPermission(h, Hooks.AFTER_DONATE_FLAG), "afterDonate");
        assertFalse(Hooks.hasPermission(h, Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG), "beforeSwapReturnDelta");
        assertFalse(Hooks.hasPermission(h, Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG), "afterSwapReturnDelta");
        assertFalse(
            Hooks.hasPermission(h, Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG), "afterAddLiquidityReturnDelta"
        );
        assertFalse(
            Hooks.hasPermission(h, Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG), "afterRemoveLiquidityReturnDelta"
        );
    }
}
