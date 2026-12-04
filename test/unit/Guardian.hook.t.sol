// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {Guardian} from "../../src/Guardian.sol";
import {SURCHARGE_MODE_NORMAL, SURCHARGE_MODE_OFF, SURCHARGE_MODE_REDUCED} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {ICuratedVault} from "../../src/interfaces/ICuratedVault.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockCuratedVault} from "../mocks/MockCuratedVault.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";
import {RoleMatrix} from "../utils/RoleMatrix.sol";

/// @notice F3: the Guardian against the real CuratedHook (strategy and vault still mocks). Tightening works on main.
///         Relaxing through the Guardian needs D5's guardian relax branch (H-a): those tests are tagged post-D5 and
///         skipped until D5 merges (F2b follow-up removes the skips).
contract GuardianHookTest is CuratedHookFixtures, RoleMatrix {
    bytes32 internal constant R = "hook";

    Guardian internal g;
    MockStrategyManager internal ms;
    MockCuratedVault internal mv;
    address internal timelock = makeAddr("timelock");
    address internal multisig = makeAddr("guardianMultisig");
    address internal monitorBot = makeAddr("monitor");

    function setUp() public {
        vm.recordLogs();
        deployCuratedHookStack();
        ms = new MockStrategyManager(IERC20(address(usdc)));
        mv = new MockCuratedVault(IERC20(address(usdc)), IStrategyManager(address(ms)));
        g = new Guardian(
            timelock,
            ICuratedHook(address(curatedHook)),
            IStrategyManager(address(ms)),
            ICuratedVault(address(mv)),
            1.5e18
        );
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, address(g));
        handOver(address(curatedHook), address(this), timelock);
        vm.startPrank(timelock);
        g.grantRole(Roles.GUARDIAN_ROLE, multisig);
        g.grantRole(Roles.MONITOR_ROLE, monitorBot);
        vm.stopPrank();
        recordRoleLogs();
    }

    function test_hook_guardianIsContractOnly() public view {
        assertGuardianIsContractOnly(address(curatedHook), address(g));
        assertSoleAdmin(address(curatedHook), timelock);
    }

    function test_hook_tightenReduced_lowersCap() public {
        vm.prank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);
        (uint256 saved, uint256 applied) = g.savedCaps();
        assertEq(saved, 2e18);
        assertEq(applied, 1.5e18);
    }

    function test_hook_tightenOff_pausesSurcharge() public {
        vm.prank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        assertTrue(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);
    }

    /// @notice A multisig or monitor key cannot reach the hook directly: only the Guardian contract holds the role.
    function test_hook_directLeversRejectHumans() public {
        expectUnauthorized(multisig, Roles.GUARDIAN_ROLE);
        vm.prank(multisig);
        curatedHook.setSurchargePaused(true);
        expectUnauthorized(monitorBot, Roles.GUARDIAN_ROLE);
        vm.prank(monitorBot);
        curatedHook.setMaxMultiplier(1e18);
    }

    /// @notice post-D5: the multisig clears a monitor-set OFF and REDUCED through the Guardian; the hook is unpaused
    ///         and its cap restored. SKIPPED until D5 (H-a) merges.
    function test_hook_relax_postD5() public {
        vm.skip(true);
        vm.prank(monitorBot);
        g.tightenSurcharge(SURCHARGE_MODE_OFF, R);
        vm.prank(multisig);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        assertFalse(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
        assertEq(g.surchargeMode(), SURCHARGE_MODE_NORMAL);
    }

    /// @notice post-D5: a timelock-initiated relax through the Guardian also reaches the hook. SKIPPED until D5.
    function test_hook_timelockRelaxThroughGuardian_postD5() public {
        vm.skip(true);
        vm.prank(multisig);
        g.tightenSurcharge(SURCHARGE_MODE_REDUCED, R);
        vm.prank(timelock);
        g.relaxSurcharge(SURCHARGE_MODE_NORMAL, R);
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
    }
}
