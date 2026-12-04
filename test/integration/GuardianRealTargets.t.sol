// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {Guardian} from "../../src/Guardian.sol";
import {
    GUARDIAN_FLAG_DEPOSITS,
    GUARDIAN_FLAG_EXIT,
    GUARDIAN_FLAG_FALLBACK,
    RecentreParams,
    SET_BY_MONITOR,
    SET_BY_NONE,
    SURCHARGE_MODE_NORMAL,
    SURCHARGE_MODE_OFF,
    SURCHARGE_MODE_REDUCED
} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {ICuratedVault} from "../../src/interfaces/ICuratedVault.sol";
import {IGuardian} from "../../src/interfaces/IGuardian.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockCuratedVault} from "../mocks/MockCuratedVault.sol";
import {RoleMatrix} from "../utils/RoleMatrix.sol";
import {StrategyManagerFixtures} from "../utils/StrategyManagerFixtures.sol";

/// @title F4a — the Guardian against the real targets on main
/// @notice Stack: the real CuratedHook (D5) and the real StrategyManager (E1), with MockCuratedVault standing in for
///         the vault until E5. Live today: `revokeKeeper` on the real StrategyManager (only the Guardian may call it,
///         it only revokes, and the Guardian cannot grant), all-or-nothing flag changes against the real
///         StrategyManager (T21; written to hold before and after E4), and hook/vault flags leaving the real
///         strategy untouched.
///         F4b: the `_postE4` / `_postE5` tests are written now and SKIPPED until E4 (strategy fallback, exit, pull,
///         restore) and E5 (CuratedVault) merge; F4b swaps the mock vault for E5's and removes the skips.
contract GuardianRealTargetsTest is StrategyManagerFixtures, RoleMatrix {
    bytes32 internal constant R = "f4";

    Guardian internal g;
    ICuratedVault internal vault; // MockCuratedVault until E5
    address internal timelock = makeAddr("timelock");
    address internal multisig = makeAddr("guardianMultisig");
    address internal monitorBot = makeAddr("monitorBot");
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        vm.recordLogs();
        deployAll(); // real hook + real StrategyManager (registered, pool initialized, vault stub bound)
        vault = ICuratedVault(address(new MockCuratedVault(IERC20(address(usdc)), IStrategyManager(address(sm)))));
        g = new Guardian(timelock, ICuratedHook(address(curatedHook)), IStrategyManager(address(sm)), vault, 1.5e18);

        curatedHook.grantRole(Roles.GUARDIAN_ROLE, address(g));
        sm.grantRole(Roles.GUARDIAN_ROLE, address(g));
        sm.grantRole(Roles.KEEPER_ROLE, keeper);
        handOver(address(curatedHook), address(this), timelock);
        handOver(address(sm), address(this), timelock);

        vm.startPrank(timelock);
        g.grantRole(Roles.GUARDIAN_ROLE, multisig);
        g.grantRole(Roles.MONITOR_ROLE, monitorBot);
        vm.stopPrank();
        recordRoleLogs();
    }

    // ================================================================== setup sanity

    function test_realTargets_guardianIsContractOnly() public view {
        assertGuardianIsContractOnly(address(curatedHook), address(g));
        assertGuardianIsContractOnly(address(sm), address(g));
        assertSoleAdmin(address(sm), timelock);
        assertSoleAdmin(address(curatedHook), timelock);
    }

    // ================================================================== revokeKeeper (live on the real StrategyManager)

    function test_realStrategy_revokeKeeper_throughGuardian() public {
        vm.prank(timelock);
        sm.grantRole(Roles.HEDGE_REPORTER_ROLE, keeper); // an unrelated role on the same key
        vm.expectEmit(address(g));
        emit IGuardian.KeeperRevoked(keeper, multisig, R);
        vm.prank(multisig);
        g.revokeKeeper(keeper, R);
        assertFalse(sm.hasRole(Roles.KEEPER_ROLE, keeper), "revoked on the real strategy");
        assertTrue(sm.hasRole(Roles.HEDGE_REPORTER_ROLE, keeper), "only KEEPER_ROLE");
        assertEq(MockCuratedVault(address(vault)).lastRevokedKeeper(), keeper, "fan-out to the vault");
        assertEq(sm.getRoleAdmin(Roles.KEEPER_ROLE), ADMIN_ROLE);
    }

    function test_realStrategy_revokeKeeper_monitorCannot() public {
        expectUnauthorized(monitorBot, Roles.GUARDIAN_ROLE);
        vm.prank(monitorBot);
        g.revokeKeeper(keeper, R);
        assertTrue(sm.hasRole(Roles.KEEPER_ROLE, keeper));
    }

    /// @notice "Targets accept only the Guardian": no human key (multisig, monitor, keeper, stranger) and not even
    ///         the timelock can call the real StrategyManager's revokeKeeper (the timelock uses revokeRole).
    function test_realStrategy_acceptsOnlyGuardian_revokeKeeper() public {
        bytes memory data = abi.encodeCall(IStrategyManager.revokeKeeper, (keeper));
        address[5] memory callers = [multisig, monitorBot, keeper, stranger, timelock];
        for (uint256 i; i < callers.length; ++i) {
            assertCallUnauthorized(address(sm), data, callers[i], Roles.GUARDIAN_ROLE);
        }
        assertTrue(sm.hasRole(Roles.KEEPER_ROLE, keeper));
    }

    function test_realStrategy_guardianCannotGrantKeeper() public {
        address k2 = makeAddr("keeper2");
        assertCallUnauthorized(
            address(sm), abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, k2)), address(g), ADMIN_ROLE
        );
        assertFalse(sm.hasRole(Roles.KEEPER_ROLE, k2));
    }

    /// @notice The multisig calls every Guardian function (fuzzed order and arguments) and grantRole on the real
    ///         StrategyManager directly: the KEEPER_ROLE holder set on the strategy never grows (RoleMatrix replay).
    function testFuzz_realStrategy_multisigCannotGrantKeeper_anyRoute(uint256 seed, address account, bytes32 reason)
        public
    {
        uint256 before = holdersOf(address(sm), Roles.KEEPER_ROLE).length;
        vm.startPrank(multisig);
        for (uint256 i; i < 12; ++i) {
            uint256 op = (seed >> (i * 4)) & 15;
            bytes memory data;
            if (op == 0) data = abi.encodeCall(IGuardian.tightenSurcharge, (uint8(seed >> 200) % 3, reason));
            else if (op == 1) data = abi.encodeCall(IGuardian.activateFallback, (reason));
            else if (op == 2) data = abi.encodeCall(IGuardian.pauseDeposits, (reason));
            else if (op == 3) data = abi.encodeCall(IGuardian.enterExit, (reason));
            else if (op == 4) data = abi.encodeCall(IGuardian.revokeKeeper, (account, reason));
            else if (op == 5) data = abi.encodeCall(IGuardian.relaxSurcharge, (uint8(seed >> 208) % 3, reason));
            else if (op == 6) data = abi.encodeCall(IGuardian.deactivateFallback, (reason));
            else if (op == 7) data = abi.encodeCall(IGuardian.unpauseDeposits, (reason));
            else if (op == 8) data = abi.encodeCall(IGuardian.leaveExit, (reason));
            else if (op == 9) data = abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, account));
            if (data.length != 0) {
                (bool ok,) = address(g).call(data);
                ok;
            }
            (bool okS,) = address(sm).call(abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, account)));
            assertFalse(okS, "direct grant on the strategy");
        }
        vm.stopPrank();
        recordRoleLogs();
        assertLe(holdersOf(address(sm), Roles.KEEPER_ROLE).length, before);
    }

    // ================================================================== T21 all-or-nothing (holds before and after E4)

    /// @notice activateFallback against the real StrategyManager: either it succeeds and both read true, or the target
    ///         reverts (before E4: NotImplemented) and the Guardian's flag and provenance are unchanged.
    function test_realStrategy_fallback_allOrNothing() public {
        vm.prank(monitorBot);
        try g.activateFallback(R) {
            assertTrue(g.fallbackActive());
            assertTrue(sm.fallbackActive());
            assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK), SET_BY_MONITOR);
        } catch {
            assertFalse(g.fallbackActive());
            assertFalse(sm.fallbackActive());
            assertEq(g.setBy(GUARDIAN_FLAG_FALLBACK), SET_BY_NONE);
        }
    }

    /// @notice enterExit against the real StrategyManager: all or nothing, including the deposits pause it carries.
    function test_realStrategy_exit_allOrNothing() public {
        vm.prank(multisig);
        try g.enterExit(R) {
            assertTrue(g.exitMode() && sm.exitMode());
            assertTrue(g.depositsPaused() && vault.depositsPaused());
        } catch {
            assertFalse(g.exitMode() || sm.exitMode());
            assertFalse(g.depositsPaused() || vault.depositsPaused(), "deposit pause rolled back with exit");
            assertEq(g.setBy(GUARDIAN_FLAG_EXIT), SET_BY_NONE);
            assertEq(g.setBy(GUARDIAN_FLAG_DEPOSITS), SET_BY_NONE);
        }
    }

    /// @notice Hook and vault flags leave the real StrategyManager untouched (independence, live part).
    function test_realTargets_hookAndVaultFlags_leaveStrategyUntouched() public {
        bool fb = sm.fallbackActive();
        bool ex = sm.exitMode();
        bool pulled = sm.isPulled();
        vm.startPrank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        g.pauseDeposits(R);
        vm.stopPrank();
        assertTrue(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);
        assertTrue(vault.depositsPaused());
        assertEq(sm.fallbackActive(), fb);
        assertEq(sm.exitMode(), ex);
        assertEq(sm.isPulled(), pulled);

        vm.startPrank(multisig); // monitor-set: the multisig clears them
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        g.unpauseDeposits(R);
        vm.stopPrank();
        assertFalse(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
        assertFalse(vault.depositsPaused());
        assertEq(sm.fallbackActive(), fb);
        assertEq(sm.exitMode(), ex);
    }

    // ================================================================== F4b: post-E4 (SKIPPED until E4 merges)

    /// @notice post-E4: fallback set by the monitor reaches the real strategy and only it; the multisig clears it.
    function test_realStrategy_fallback_relaxByProvenance_postE4() public {
        vm.skip(true);
        vm.prank(monitorBot);
        g.activateFallback(R);
        assertTrue(sm.fallbackActive());
        assertFalse(curatedHook.surchargePaused());
        assertFalse(vault.depositsPaused());
        expectUnauthorized(monitorBot, ADMIN_ROLE);
        vm.prank(monitorBot);
        g.deactivateFallback(R);
        vm.prank(multisig);
        g.deactivateFallback(R);
        assertFalse(sm.fallbackActive());
    }

    /// @notice post-E4: exit pulls the position, blocks restore, pauses deposits; only the timelock leaves it.
    function test_realStrategy_exit_pullsAndBlocksRestore_postE4() public {
        vm.skip(true);
        vm.prank(multisig);
        g.enterExit(R);
        assertTrue(sm.exitMode());
        assertTrue(sm.isPulled());
        assertEq(sm.activePosition().liquidity, 0);
        assertTrue(vault.depositsPaused());
        RecentreParams memory p;
        p.deadline = block.timestamp;
        vm.prank(keeper);
        vm.expectRevert(IStrategyManager.StrategyManager__ExitMode.selector);
        sm.restore(p);
        expectUnauthorized(multisig, ADMIN_ROLE);
        vm.prank(multisig);
        g.leaveExit(R);
        vm.prank(timelock);
        g.leaveExit(R);
        assertFalse(sm.exitMode());
        assertTrue(vault.depositsPaused(), "deposits stay paused after leaving exit");
    }

    /// @notice post-E4: only the Guardian contract may call the strategy's levers (no human key, not the keeper).
    function test_realStrategy_acceptsOnlyGuardian_levers_postE4() public {
        vm.skip(true);
        bytes[2] memory calls = [
            abi.encodeCall(IStrategyManager.setFallbackActive, (true)),
            abi.encodeCall(IStrategyManager.setExitMode, (true))
        ];
        address[4] memory callers = [multisig, monitorBot, keeper, stranger];
        for (uint256 c; c < calls.length; ++c) {
            for (uint256 i; i < callers.length; ++i) {
                assertCallUnauthorized(address(sm), calls[c], callers[i], Roles.GUARDIAN_ROLE);
            }
        }
    }

    // ================================================================== F4b: post-E5 (SKIPPED until E5 merges)

    /// @notice post-E5: each flag changes only its own target, on the real hook, strategy and vault.
    function test_realTargets_eachFlag_appliesOnlyItsAction_postE5() public {
        vm.skip(true);
        vm.prank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        _assertTargets(false, false, false, false);
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);
        vm.prank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        _assertTargets(true, false, false, false);
        vm.prank(monitorBot);
        g.activateFallback(R);
        _assertTargets(true, true, false, false);
        vm.prank(monitorBot);
        g.pauseDeposits(R);
        _assertTargets(true, true, true, false);
        vm.prank(multisig);
        g.enterExit(R);
        _assertTargets(true, true, true, true);
    }

    /// @notice post-E5: each flag set and cleared alone leaves the other three targets untouched.
    function test_realTargets_flagsIndependent_postE5() public {
        vm.skip(true);
        vm.startPrank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        _assertTargets(true, false, false, false);
        vm.stopPrank();
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        vm.prank(monitorBot);
        g.activateFallback(R);
        _assertTargets(false, true, false, false);
        vm.prank(multisig);
        g.deactivateFallback(R);
        vm.prank(monitorBot);
        g.pauseDeposits(R);
        _assertTargets(false, false, true, false);
        vm.prank(multisig);
        g.unpauseDeposits(R);
        _assertTargets(false, false, false, false);
    }

    /// @notice post-E5: deposits paused by the Guardian block deposits on the real vault; withdrawals stay open.
    function test_realVault_pauseDeposits_withdrawalsOpen_postE5() public {
        vm.skip(true);
        usdc.mint(alice, 1000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), type(uint256).max);
        uint256 shares = vault.deposit(500e6, alice);
        vm.stopPrank();
        vm.prank(monitorBot);
        g.pauseDeposits(R);
        vm.prank(alice);
        vm.expectRevert(ICuratedVault.CuratedVault__DepositsPaused.selector);
        vault.deposit(1e6, alice);
        vm.prank(alice);
        vault.redeem(shares / 2, alice, alice);
    }

    /// @notice post-E5: only the Guardian contract may call the vault's levers.
    function test_realVault_acceptsOnlyGuardian_postE5() public {
        vm.skip(true);
        bytes[2] memory calls = [
            abi.encodeCall(ICuratedVault.setDepositsPaused, (true)),
            abi.encodeCall(ICuratedVault.revokeKeeper, (keeper))
        ];
        address[4] memory callers = [multisig, monitorBot, keeper, stranger];
        for (uint256 c; c < calls.length; ++c) {
            for (uint256 i; i < callers.length; ++i) {
                assertCallUnauthorized(address(vault), calls[c], callers[i], Roles.GUARDIAN_ROLE);
            }
        }
    }

    // ================================================================== helpers

    function _assertTargets(bool off, bool fb, bool dep, bool ex) internal view {
        assertEq(curatedHook.surchargePaused(), off);
        assertEq(g.surchargeMode() == SURCHARGE_MODE_OFF, off);
        assertEq(sm.fallbackActive(), fb);
        assertEq(g.fallbackActive(), fb);
        assertEq(vault.depositsPaused(), dep);
        assertEq(g.depositsPaused(), dep);
        assertEq(sm.exitMode(), ex);
        assertEq(g.exitMode(), ex);
    }
}
