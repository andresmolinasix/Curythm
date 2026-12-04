// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {StrategyManager} from "../../src/StrategyManager.sol";
import {RECENTRE_METHOD_B, RangeConfig, RecentreParams} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {ILendingAdapter} from "../../src/interfaces/ILendingAdapter.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";

import {StrategyManagerFixtures, VaultStub} from "../utils/StrategyManagerFixtures.sol";

/// @notice E1 configuration and wiring: constructor checks, RangeConfig bounds (deviation bound [50, 500]),
///         one-shot `bindVault`, the vault's `onDeposit` / `payWithdrawal`, default views and the E2–E7 stubs.
contract StrategyManagerConfigTest is StrategyManagerFixtures {
    function setUp() public {
        deployAll();
    }

    // ================================================================== constructor

    function test_constructor_revertsOnZeroAddresses() public {
        RangeConfig memory c = defaultRangeConfig();
        ICuratedHook h = ICuratedHook(address(curatedHook));
        IERC20 u = IERC20(address(usdc));
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        new StrategyManager(IPoolManager(address(0)), h, u, address(this), c);
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        new StrategyManager(manager, ICuratedHook(address(0)), u, address(this), c);
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        new StrategyManager(manager, h, IERC20(address(0)), address(this), c);
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        new StrategyManager(manager, h, u, address(0), c);
    }

    function test_constructor_revertsOnBadConfig() public {
        RangeConfig memory c = defaultRangeConfig();
        c.maxPoolOracleDeviationBps = 49;
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        new StrategyManager(manager, ICuratedHook(address(curatedHook)), IERC20(address(usdc)), address(this), c);
    }

    function test_constructor_storesWiringAndDefaults() public view {
        assertEq(sm.hook(), address(curatedHook));
        assertEq(address(sm.poolManager()), address(manager));
        assertEq(address(sm.usdc()), address(usdc));
        assertEq(sm.vault(), smVault);
        assertEq(sm.DEFAULT_POOL_ORACLE_DEVIATION_BPS(), 100);
        assertEq(sm.rangeConfig().maxPoolOracleDeviationBps, 100);

        PoolKey memory k = sm.poolKey();
        PoolKey memory hk = curatedHook.poolKey();
        assertEq(keccak256(abi.encode(k)), keccak256(abi.encode(hk)), "same PoolKey as the hook");
        assertEq(PoolId.unwrap(sm.poolId()), PoolId.unwrap(poolId));
    }

    /// @notice State owned by later tasks reads as its v1 default until they land.
    function test_views_laterTaskDefaults() public view {
        assertEq(address(sm.swapAdapter()), address(0));
        assertEq(address(sm.lendingAdapter()), address(0));
        assertFalse(sm.lendingEnabled());
        assertFalse(sm.fallbackActive());
        assertFalse(sm.isPulled());
        assertFalse(sm.exitMode());
        assertEq(sm.venueDepositAddress(), address(0));
        assertEq(sm.maxMarginTransferUsdc(), 0);
        assertEq(sm.marginSent(), 0);
        assertEq(sm.marginReturned(), 0);
        assertEq(sm.idleEth(), 0);
        assertEq(sm.idleUsdc(), 0);
        assertEq(sm.activePosition().liquidity, 0);
    }

    // ================================================================== setRangeConfig

    /// @notice Owner, 2026-12-03: the deviation bound's timelock range is [50, 500].
    function test_setRangeConfig_deviationBounds() public {
        _setDeviationOk(50);
        _setDeviationOk(500);
        _setDeviationReverts(49);
        _setDeviationReverts(501);
    }

    function test_setRangeConfig_storesAndEmits() public {
        RangeConfig memory c = defaultRangeConfig();
        c.widthBelowBps = 500;
        c.method = RECENTRE_METHOD_B;
        c.maxPoolOracleDeviationBps = 250;
        vm.expectEmit(address(sm));
        emit IStrategyManager.RangeConfigSet(c);
        sm.setRangeConfig(c);
        assertEq(keccak256(abi.encode(sm.rangeConfig())), keccak256(abi.encode(c)));
    }

    function test_setRangeConfig_otherBounds() public {
        RangeConfig memory c;

        c = defaultRangeConfig();
        c.widthBelowBps = 50;
        c.edgeBufferBps = 49;
        sm.setRangeConfig(c);
        c.widthBelowBps = 49;
        c.edgeBufferBps = 0;
        _expectBadConfig(c);

        c = defaultRangeConfig();
        c.widthAboveBps = 5000;
        sm.setRangeConfig(c);
        c.widthAboveBps = 5001;
        _expectBadConfig(c);

        c = defaultRangeConfig();
        c.widthBelowBps = 5001;
        _expectBadConfig(c);

        c = defaultRangeConfig();
        c.widthAboveBps = 49;
        c.edgeBufferBps = 0;
        _expectBadConfig(c);

        // edge buffer must sit inside both band halves
        c = defaultRangeConfig();
        c.edgeBufferBps = 429;
        sm.setRangeConfig(c);
        c.edgeBufferBps = 430;
        _expectBadConfig(c);

        c = defaultRangeConfig();
        c.edgeDwell = 1 days;
        sm.setRangeConfig(c);
        c.edgeDwell = 1 days + 1;
        _expectBadConfig(c);

        c = defaultRangeConfig();
        c.method = 2;
        _expectBadConfig(c);

        c = defaultRangeConfig();
        c.maxSlippageBps = 1;
        sm.setRangeConfig(c);
        c.maxSlippageBps = 500;
        sm.setRangeConfig(c);
        c.maxSlippageBps = 0;
        _expectBadConfig(c);
        c.maxSlippageBps = 501;
        _expectBadConfig(c);
    }

    // ================================================================== bindVault

    function test_bindVault_oneShot() public {
        address other = address(new VaultStub());
        vm.expectRevert(StrategyManager.StrategyManager__VaultAlreadyBound.selector);
        sm.bindVault(other);
    }

    function test_bindVault_rejectsZeroAndEoa_thenBindsAndEmits() public {
        StrategyManager fresh = new StrategyManager(
            manager, ICuratedHook(address(curatedHook)), IERC20(address(usdc)), address(this), defaultRangeConfig()
        );
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        fresh.bindVault(address(0));
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        fresh.bindVault(alice);

        address v = address(new VaultStub());
        vm.expectEmit(address(fresh));
        emit StrategyManager.VaultBound(v);
        fresh.bindVault(v);
        assertEq(fresh.vault(), v);
    }

    // ================================================================== vault entry points

    function test_onDeposit_onlyVault() public {
        vm.expectRevert(abi.encodeWithSelector(IStrategyManager.StrategyManager__NotVault.selector, alice));
        vm.prank(alice);
        sm.onDeposit(1);
    }

    function test_onDeposit_creditsIdleAndEmits() public {
        usdc.mint(address(sm), 1000e6);
        vm.expectEmit(address(sm));
        emit IStrategyManager.DepositReceived(1000e6);
        vm.prank(smVault);
        sm.onDeposit(1000e6);
        assertEq(sm.idleUsdc(), 1000e6);
    }

    /// @notice The vault must transfer before calling; USDC already counted as idle can't be counted twice.
    function test_onDeposit_revertsIfNotReceived() public {
        fundIdle(0, 500e6);
        usdc.mint(address(sm), 100e6);
        vm.expectRevert(
            abi.encodeWithSelector(StrategyManager.StrategyManager__DepositNotReceived.selector, 101e6, 100e6)
        );
        vm.prank(smVault);
        sm.onDeposit(101e6);
    }

    function test_payWithdrawal_onlyVault() public {
        vm.expectRevert(abi.encodeWithSelector(IStrategyManager.StrategyManager__NotVault.selector, alice));
        vm.prank(alice);
        sm.payWithdrawal(alice, 1);
    }

    function test_payWithdrawal_paysFromIdleAndEmits() public {
        fundIdle(0, 1000e6);
        uint256 before = usdc.balanceOf(bob);
        vm.expectEmit(address(sm));
        emit IStrategyManager.WithdrawalPaid(bob, 400e6);
        vm.prank(smVault);
        sm.payWithdrawal(bob, 400e6);
        assertEq(usdc.balanceOf(bob), before + 400e6);
        assertEq(sm.idleUsdc(), 600e6);
    }

    function test_payWithdrawal_revertsAboveIdle() public {
        fundIdle(0, 1000e6);
        vm.expectRevert(
            abi.encodeWithSelector(IStrategyManager.StrategyManager__InsufficientIdleUsdc.selector, 1000e6 + 1, 1000e6)
        );
        vm.prank(smVault);
        sm.payWithdrawal(bob, 1000e6 + 1);
    }

    // ================================================================== E2–E7 stubs

    /// @notice Every function owned by a later task reverts `StrategyManager__NotImplemented()` (list in changes/E1.md).
    function test_stubs_revertNotImplemented() public {
        RecentreParams memory rp;
        bytes[] memory calls = new bytes[](17);
        calls[0] = abi.encodeCall(IStrategyManager.shouldRecentre, ());
        calls[1] = abi.encodeCall(IStrategyManager.targetRange, ());
        calls[2] = abi.encodeCall(IStrategyManager.recentre, (rp));
        calls[3] = abi.encodeCall(IStrategyManager.pokeEdge, ());
        calls[4] = abi.encodeCall(IStrategyManager.deployIdle, (rp));
        calls[5] = abi.encodeCall(IStrategyManager.reducePosition, (1, rp));
        calls[6] = abi.encodeCall(IStrategyManager.pull, ());
        calls[7] = abi.encodeCall(IStrategyManager.restore, (rp));
        calls[8] = abi.encodeCall(IStrategyManager.sendMarginToVenue, (1));
        calls[9] = abi.encodeCall(IStrategyManager.returnMarginFromVenue, (1));
        calls[10] = abi.encodeCall(IStrategyManager.setFallbackActive, (true));
        calls[11] = abi.encodeCall(IStrategyManager.setFallbackActive, (false));
        calls[12] = abi.encodeCall(IStrategyManager.setExitMode, (true));
        calls[13] = abi.encodeCall(IStrategyManager.setVenueDepositAddress, (alice));
        calls[14] = abi.encodeCall(IStrategyManager.setMaxMarginTransfer, (1));
        calls[15] = abi.encodeCall(IStrategyManager.setSwapAdapter, (ISwapAdapter(alice)));
        calls[16] = abi.encodeCall(IStrategyManager.setLendingAdapter, (ILendingAdapter(alice), false));
        for (uint256 i; i < calls.length; ++i) {
            (bool ok, bytes memory ret) = address(sm).call(calls[i]);
            assertFalse(ok, "stub must revert");
            assertEq(
                ret, abi.encodeWithSelector(StrategyManager.StrategyManager__NotImplemented.selector), "NotImplemented"
            );
        }
    }

    // ================================================================== helpers

    function _setDeviationOk(uint256 bps) internal {
        setDeviationBound(bps);
        assertEq(sm.rangeConfig().maxPoolOracleDeviationBps, bps);
    }

    function _setDeviationReverts(uint256 bps) internal {
        RangeConfig memory c = sm.rangeConfig();
        c.maxPoolOracleDeviationBps = bps;
        _expectBadConfig(c);
    }

    function _expectBadConfig(RangeConfig memory c) internal {
        vm.expectRevert(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector);
        sm.setRangeConfig(c);
    }
}
