// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {Guardian} from "../../src/Guardian.sol";
import {HookConfig} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {ICuratedVault} from "../../src/interfaces/ICuratedVault.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockCuratedHook} from "../mocks/MockCuratedHook.sol";
import {MockCuratedVault} from "../mocks/MockCuratedVault.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {RoleMatrix} from "./RoleMatrix.sol";

/// @title RoleCheckingTarget — a strategy/vault stand-in with the approved E role rules (F1, design/changes/F1.md)
/// @notice Only GUARDIAN_ROLE may call the guardian levers (both directions; the provenance rules live in the
///         Guardian) and `revokeKeeper`, which only revokes KEEPER_ROLE. KEEPER_ROLE's admin stays DEFAULT_ADMIN_ROLE.
///         Used where the mocks (no roles) cannot show "never grants": lane E's real contracts replace it in F4.
contract RoleCheckingTarget is AccessControl {
    bool public fallbackActive;
    bool public exitMode;
    bool public depositsPaused;

    constructor(address admin) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    function setFallbackActive(bool a) external onlyRole(Roles.GUARDIAN_ROLE) {
        fallbackActive = a;
    }

    function setExitMode(bool e) external onlyRole(Roles.GUARDIAN_ROLE) {
        exitMode = e;
    }

    function setDepositsPaused(bool p) external onlyRole(Roles.GUARDIAN_ROLE) {
        depositsPaused = p;
    }

    function revokeKeeper(address keeper) external onlyRole(Roles.GUARDIAN_ROLE) {
        _revokeRole(Roles.KEEPER_ROLE, keeper);
    }
}

/// @title GuardianFixtures — a Guardian over the T0.2 mocks (F3)
/// @notice Targets: MockCuratedHook (cap 2e18), MockStrategyManager, MockCuratedVault. Roles on the Guardian:
///         `timelock` = DEFAULT_ADMIN_ROLE, `multisig` = GUARDIAN_ROLE, `monitor` = MONITOR_ROLE, `both` = GUARDIAN_ROLE
///         and MONITOR_ROLE. The mocks have no access control; `vm.expectCall` checks that the Guardian made each call.
abstract contract GuardianFixtures is RoleMatrix {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant HOOK_CAP = 2e18;

    MockERC20 internal usdcToken;
    MockCuratedHook internal mHook;
    MockStrategyManager internal mStrategy;
    MockCuratedVault internal mVault;
    Guardian internal g;

    address internal timelock = makeAddr("timelock");
    address internal multisig = makeAddr("guardianMultisig");
    address internal monitor = makeAddr("monitor");
    address internal both = makeAddr("bothRoles");
    address internal stranger = makeAddr("stranger");

    function deployGuardian() internal {
        usdcToken = new MockERC20("USD Coin", "USDC", 6);
        mHook = new MockCuratedHook();
        HookConfig memory c;
        c.maxMultiplierWad = HOOK_CAP;
        mHook.setConfig(c);
        mStrategy = new MockStrategyManager(IERC20(address(usdcToken)));
        mVault = new MockCuratedVault(IERC20(address(usdcToken)), IStrategyManager(address(mStrategy)));
        g = new Guardian(
            timelock,
            ICuratedHook(address(mHook)),
            IStrategyManager(address(mStrategy)),
            ICuratedVault(address(mVault)),
            1.5e18
        );
        vm.startPrank(timelock);
        g.grantRole(Roles.GUARDIAN_ROLE, multisig);
        g.grantRole(Roles.MONITOR_ROLE, monitor);
        g.grantRole(Roles.GUARDIAN_ROLE, both);
        g.grantRole(Roles.MONITOR_ROLE, both);
        vm.stopPrank();
    }

    function hookCap() internal view returns (uint256) {
        return mHook.config().maxMultiplierWad;
    }
}
