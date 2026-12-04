// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {CuratedVault} from "../../src/CuratedVault.sol";
import {ICuratedVault} from "../../src/interfaces/ICuratedVault.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";

/// @notice DEMO vault-lite (2026-12-03): pricing with the 10 bps haircut, buffer-capped withdrawals, cap, pause, NAV
///         guard, governance bounds. Strategy = MockStrategyManager (NAV = its USDC balance + `otherNav`).
contract CuratedVaultTest is Test {
    uint256 internal constant OFFSET = 1e6; // 10 ** _decimalsOffset()

    MockERC20 internal usdc;
    MockStrategyManager internal ms;
    CuratedVault internal vault;

    address internal timelock = makeAddr("timelock");
    address internal guardian = makeAddr("guardianContract");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        ms = new MockStrategyManager(IERC20(address(usdc)));
        vault = new CuratedVault(IERC20(address(usdc)), IStrategyManager(address(ms)), timelock);
        ms.setVault(address(vault));
        vm.prank(timelock);
        vault.grantRole(Roles.GUARDIAN_ROLE, guardian);
        _fund(alice, 1_000_000e6);
        _fund(bob, 1_000_000e6);
    }

    // ================================================================== pricing

    function test_deposit_sharesAtNavPlusHaircut() public {
        uint256 exp = _sharesIn(1000e6);
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);
        assertEq(shares, exp);
        assertEq(usdc.balanceOf(address(ms)), 1000e6, "forwarded to the strategy");
        assertEq(usdc.balanceOf(address(vault)), 0);
        assertEq(vault.totalAssets(), 1000e6);

        ms.setOtherNav(100e6); // NAV 1100
        uint256 plain = Math.mulDiv(1000e6, vault.totalSupply() + OFFSET, vault.totalAssets() + 1);
        exp = _sharesIn(1000e6);
        vm.prank(bob);
        shares = vault.deposit(1000e6, bob);
        assertEq(shares, exp);
        assertApproxEqAbs(shares, plain * 10_000 / 10_010, 1, "priced at NAV * 1.001");
    }

    function test_mint_assetsAtNavPlusHaircut() public {
        vm.prank(alice);
        vault.deposit(1000e6, alice);
        ms.setOtherNav(50e6);
        uint256 shares = 1e15;
        uint256 exp = Math.mulDiv(
            shares * 10_010, vault.totalAssets() + 1, (vault.totalSupply() + OFFSET) * 10_000, Math.Rounding.Ceil
        );
        uint256 before = usdc.balanceOf(bob);
        vm.prank(bob);
        uint256 assets = vault.mint(shares, bob);
        assertEq(assets, exp);
        assertEq(before - usdc.balanceOf(bob), exp);
        assertEq(vault.balanceOf(bob), shares);
    }

    function test_redeem_fromBuffer_atNavMinusHaircut() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);
        uint256 exp = _assetsOut(shares);
        uint256 before = usdc.balanceOf(alice);
        vm.prank(alice);
        uint256 assets = vault.redeem(shares, alice, alice);
        assertEq(assets, exp);
        assertEq(usdc.balanceOf(alice) - before, exp, "paid by the strategy");
        // Sole holder: the deposit haircut stays in the pool and comes back, so the round trip costs ~h.
        assertApproxEqAbs(assets, uint256(1000e6) * 9990 / 10_000, 2, "sole-holder round trip costs ~h");
        assertEq(vault.balanceOf(alice), 0);
    }

    function test_withdraw_fromBuffer_burnsSharesAtNavMinusHaircut() public {
        vm.prank(alice);
        vault.deposit(1000e6, alice);
        uint256 exp = Math.mulDiv(
            500e6 * 10_000, vault.totalSupply() + OFFSET, (vault.totalAssets() + 1) * 9990, Math.Rounding.Ceil
        );
        uint256 before = usdc.balanceOf(alice);
        vm.prank(alice);
        uint256 burned = vault.withdraw(500e6, alice, alice);
        assertEq(burned, exp);
        assertEq(usdc.balanceOf(alice) - before, 500e6);
    }

    function test_withdraw_byApprovedCaller_spendsAllowance() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);
        vm.prank(alice);
        vault.approve(bob, shares);
        uint256 before = usdc.balanceOf(bob);
        vm.prank(bob);
        vault.redeem(shares, bob, alice);
        assertGt(usdc.balanceOf(bob), before);
        assertEq(vault.allowance(alice, bob), 0);
        vm.prank(stranger);
        vm.expectRevert();
        vault.redeem(1, stranger, bob);
    }

    // ================================================================== buffer cap

    function test_maxWithdraw_cappedAtIdle() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);
        _deployFromBuffer(900e6); // NAV unchanged, idle 100
        assertEq(vault.totalAssets(), 1000e6);
        assertEq(vault.maxWithdraw(alice), 100e6);
        uint256 maxR = vault.maxRedeem(alice);
        assertLt(maxR, shares);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, alice, 100e6 + 1, 100e6));
        vault.withdraw(100e6 + 1, alice, alice);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxRedeem.selector, alice, maxR + 1, maxR));
        vault.redeem(maxR + 1, alice, alice);

        vm.prank(alice);
        uint256 paid = vault.redeem(maxR, alice, alice);
        assertLe(paid, 100e6);
        assertEq(vault.maxWithdraw(bob), 0, "no shares");
    }

    function test_maxWithdraw_ownBalanceWhenBufferLarge() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);
        vm.prank(bob);
        vault.deposit(5000e6, bob);
        assertEq(vault.maxRedeem(alice), shares);
        assertEq(vault.maxWithdraw(alice), vault.previewRedeem(shares));
    }

    // ================================================================== cap

    function test_depositCap() public {
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, bytes32(0))
        );
        vault.setDepositCap(1500e6);

        vm.prank(timelock);
        vault.setDepositCap(1500e6);
        vm.prank(alice);
        vault.deposit(1000e6, alice);
        assertEq(vault.maxDeposit(bob), 500e6);
        assertEq(vault.maxMint(bob), vault.previewDeposit(500e6));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ICuratedVault.CuratedVault__DepositCapExceeded.selector, 600e6, 500e6));
        vault.deposit(600e6, bob);

        vm.prank(bob);
        vault.deposit(500e6, bob);
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxMint(bob), 0);
    }

    /// @notice Regression (2026-12-03): with no cap and NAV > 0, maxDeposit returned max − NAV and maxMint overflowed.
    function test_regression_maxMint_uncappedWithNav_20261203() public {
        vm.prank(alice);
        vault.deposit(1000e6, alice);
        assertEq(vault.maxDeposit(bob), type(uint256).max);
        assertEq(vault.maxMint(bob), type(uint256).max);
    }

    function test_maxMint_uncapped_isMax() public view {
        assertEq(vault.maxMint(alice), type(uint256).max);
        assertEq(vault.maxDeposit(alice), type(uint256).max);
    }

    // ================================================================== pause

    function test_pause_blocksDepositsNotWithdrawals() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);

        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, Roles.GUARDIAN_ROLE
            )
        );
        vault.setDepositsPaused(true);

        vm.prank(guardian);
        vault.setDepositsPaused(true);
        assertTrue(vault.depositsPaused());
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxMint(bob), 0);
        vm.prank(bob);
        vm.expectRevert(ICuratedVault.CuratedVault__DepositsPaused.selector);
        vault.deposit(1e6, bob);
        vm.prank(bob);
        vm.expectRevert(ICuratedVault.CuratedVault__DepositsPaused.selector);
        vault.mint(1e12, bob);

        vm.prank(alice);
        vault.redeem(shares / 2, alice, alice); // withdrawals stay open

        vm.prank(timelock);
        vault.setDepositsPaused(false);
        vm.prank(bob);
        vault.deposit(1e6, bob);
    }

    // ================================================================== NAV guard

    function test_navGuardTripped_depositRevertsAndMaxesZero() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1000e6, alice);
        ms.setNavGuardTripped(true);
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxMint(bob), 0);
        assertEq(vault.maxWithdraw(alice), 0);
        assertEq(vault.maxRedeem(alice), 0);
        vm.prank(bob);
        vm.expectRevert();
        vault.deposit(1e6, bob);
        vm.prank(alice);
        vm.expectRevert();
        vault.redeem(shares, alice, alice);
    }

    function test_zeroShares_reverts() public {
        vm.prank(alice);
        vault.deposit(1000e6, alice);
        ms.setOtherNav(int256(1e30)); // a share is worth a lot: 1 wei of USDC buys 0 shares
        vm.prank(bob);
        vm.expectRevert(ICuratedVault.CuratedVault__ZeroShares.selector);
        vault.deposit(1, bob);
    }

    // ================================================================== governance

    function test_setters_bounds() public {
        vm.startPrank(timelock);
        vm.expectRevert(ICuratedVault.CuratedVault__ParameterOutOfBounds.selector);
        vault.setBufferTargetBps(999);
        vm.expectRevert(ICuratedVault.CuratedVault__ParameterOutOfBounds.selector);
        vault.setBufferTargetBps(2001);
        vault.setBufferTargetBps(1000);
        vault.setBufferTargetBps(2000);
        vm.expectRevert(ICuratedVault.CuratedVault__ParameterOutOfBounds.selector);
        vault.setMaxQueueDelay(1 hours - 1);
        vm.expectRevert(ICuratedVault.CuratedVault__ParameterOutOfBounds.selector);
        vault.setMaxQueueDelay(24 hours + 1);
        vault.setMaxQueueDelay(1 hours);
        vm.stopPrank();
        assertEq(vault.bufferTargetBps(), 2000);
        assertEq(vault.maxQueueDelay(), 1 hours);

        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, guardian, bytes32(0))
        );
        vault.setBufferTargetBps(1200);
    }

    function test_defaults() public view {
        assertEq(vault.bufferTargetBps(), 1500);
        assertEq(vault.maxQueueDelay(), 24 hours);
        assertEq(vault.depositCap(), type(uint256).max);
        assertFalse(vault.depositsPaused());
        assertEq(address(vault.strategy()), address(ms));
        assertEq(vault.asset(), address(usdc));
        assertEq(vault.decimals(), 12);
    }

    function test_constructor_zeroAddress_reverts() public {
        vm.expectRevert(CuratedVault.CuratedVault__ZeroAddress.selector);
        new CuratedVault(IERC20(address(usdc)), IStrategyManager(address(ms)), address(0));
        vm.expectRevert(CuratedVault.CuratedVault__ZeroAddress.selector);
        new CuratedVault(IERC20(address(usdc)), IStrategyManager(address(0)), timelock);
        vm.expectRevert(CuratedVault.CuratedVault__ZeroAddress.selector);
        new CuratedVault(IERC20(address(0)), IStrategyManager(address(ms)), timelock);
    }

    function test_revokeKeeper_guardianOnly_revokeOnly() public {
        address k = makeAddr("keeper");
        vm.prank(timelock);
        vault.grantRole(Roles.KEEPER_ROLE, k);
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, Roles.GUARDIAN_ROLE
            )
        );
        vault.revokeKeeper(k);
        vm.prank(guardian);
        vault.revokeKeeper(k);
        assertFalse(vault.hasRole(Roles.KEEPER_ROLE, k));
        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, guardian, bytes32(0))
        );
        vault.grantRole(Roles.KEEPER_ROLE, k);
    }

    function test_queue_notImplemented() public {
        vm.expectRevert(CuratedVault.CuratedVault__NotImplemented.selector);
        vault.requestRedeem(1, alice);
        vm.expectRevert(CuratedVault.CuratedVault__NotImplemented.selector);
        vault.processQueue(1);
        vm.expectRevert(CuratedVault.CuratedVault__NotImplemented.selector);
        vault.claim(1);
        vm.expectRevert(CuratedVault.CuratedVault__NotImplemented.selector);
        vault.isOverdue(1);
        assertEq(vault.queueHead(), 1);
        assertEq(vault.queueTail(), 0);
        assertEq(vault.pendingShares(), 0);
        assertEq(vault.reservedAssets(), 0);
        assertEq(vault.getRequest(1).shares, 0);
    }

    // ================================================================== fuzz

    /// @notice Rounding and haircut favour the vault: an immediate deposit → redeem never returns more than paid.
    function testFuzz_roundTrip_neverProfits(uint256 seed, uint256 x, int256 pnl) public {
        seed = bound(seed, 1e6, 100_000e6);
        x = bound(x, 1, 100_000e6);
        vm.prank(alice);
        vault.deposit(seed, alice);
        ms.setOtherNav(bound(pnl, -int256(seed) / 2, int256(seed) * 10));
        vm.assume(vault.previewDeposit(x) > 0);
        vm.startPrank(bob);
        uint256 before = usdc.balanceOf(bob);
        uint256 shares = vault.deposit(x, bob);
        vault.redeem(shares, bob, bob);
        vm.stopPrank();
        assertLe(usdc.balanceOf(bob), before, "no profit");
    }

    // ================================================================== helpers

    function _fund(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.prank(who);
        usdc.approve(address(vault), type(uint256).max);
    }

    function _sharesIn(uint256 assets) internal view returns (uint256) {
        return Math.mulDiv(assets * 10_000, vault.totalSupply() + OFFSET, (vault.totalAssets() + 1) * 10_010);
    }

    function _assetsOut(uint256 shares) internal view returns (uint256) {
        return Math.mulDiv(shares * 9990, vault.totalAssets() + 1, (vault.totalSupply() + OFFSET) * 10_000);
    }

    /// @dev The strategy moves `amount` of idle USDC into a position: idle down, NAV unchanged.
    function _deployFromBuffer(uint256 amount) internal {
        usdc.burn(address(ms), amount);
        ms.setOtherNav(int256(amount));
    }
}
