// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {CuratedTimelock} from "../../src/CuratedTimelock.sol";
import {StrategyManager} from "../../src/StrategyManager.sol";
import {RangeConfig, RecentreParams} from "../../src/interfaces/CuratedTypes.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../../src/interfaces/ISwapAdapter.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockGuardian} from "../mocks/MockGuardian.sol";
import {MockSwapAdapter} from "../mocks/MockSwapAdapter.sol";
import {RoleMatrix} from "../utils/RoleMatrix.sol";
import {StrategyManagerFixtures, VaultStub} from "../utils/StrategyManagerFixtures.sol";
import {TimelockOps} from "../utils/TimelockOps.sol";

/// @notice E1 roles (design/roles.md, StrategyManager table) after the S1 handover to the real CuratedTimelock:
///         the timelock is the sole admin and the admin of every role; GUARDIAN_ROLE is held by the Guardian contract
///         only; `revokeKeeper` is GUARDIAN_ROLE-only and revoke-only; `setRangeConfig` and `bindVault` are admin-only.
contract StrategyManagerRolesTest is StrategyManagerFixtures, RoleMatrix, TimelockOps {
    uint256 internal constant TL_DELAY = 48 hours;

    address internal deployer;
    address internal govMultisig = makeAddr("govMultisig");
    address internal guardianMultisig = makeAddr("guardianMultisig");
    MockGuardian internal guardianContract;

    function setUp() public {
        deployer = address(this);
        vm.recordLogs();
        deployAll(); // includes bindVault (deploy → initialize → bind → assert → renounce)
        guardianContract = new MockGuardian();
        sm.grantRole(Roles.GUARDIAN_ROLE, address(guardianContract));
        sm.grantRole(Roles.KEEPER_ROLE, keeper);

        address[] memory proposers = new address[](1);
        proposers[0] = govMultisig;
        address[] memory cancellers = new address[](1);
        cancellers[0] = guardianMultisig;
        tl = new CuratedTimelock(TL_DELAY, proposers, proposers, cancellers);
        tlProposer = govMultisig;
        tlExecutor = govMultisig;

        handOver(address(sm), deployer, address(tl));
        recordRoleLogs();
    }

    // ================================================================== matrix

    function test_roles_handedOverToTimelock() public view {
        assertHandedOver(address(sm), deployer, address(tl));
        assertGuardianIsContractOnly(address(sm), address(guardianContract));
        address[] memory keepers = holdersOf(address(sm), Roles.KEEPER_ROLE);
        assertEq(keepers.length, 1);
        assertEq(keepers[0], keeper);
    }

    // ================================================================== setRangeConfig (timelock)

    function test_setRangeConfig_viaTimelock_bounds() public {
        _tlSetDeviation(50);
        assertEq(sm.rangeConfig().maxPoolOracleDeviationBps, 50);
        _tlSetDeviation(500);
        assertEq(sm.rangeConfig().maxPoolOracleDeviationBps, 500);

        RangeConfig memory c = defaultRangeConfig();
        c.maxPoolOracleDeviationBps = 49;
        tlRunExpectRevert(
            address(sm),
            abi.encodeCall(IStrategyManager.setRangeConfig, (c)),
            abi.encodeWithSelector(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector)
        );
        c.maxPoolOracleDeviationBps = 501;
        tlRunExpectRevert(
            address(sm),
            abi.encodeCall(IStrategyManager.setRangeConfig, (c)),
            abi.encodeWithSelector(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector)
        );
    }

    function test_setRangeConfig_revertsForNonAdmin() public {
        bytes memory data = abi.encodeCall(IStrategyManager.setRangeConfig, (defaultRangeConfig()));
        address[5] memory callers = [deployer, address(guardianContract), keeper, govMultisig, alice];
        for (uint256 i; i < callers.length; ++i) {
            assertCallUnauthorized(address(sm), data, callers[i], ADMIN_ROLE);
        }
    }

    // ================================================================== bindVault

    function test_bindVault_revertsForNonAdmin() public {
        address v = address(new VaultStub());
        bytes memory data = abi.encodeCall(StrategyManager.bindVault, (v));
        assertCallUnauthorized(address(sm), data, deployer, ADMIN_ROLE);
        assertCallUnauthorized(address(sm), data, address(guardianContract), ADMIN_ROLE);
    }

    /// @notice One-shot even for the timelock: the binding made before the handover is final.
    function test_bindVault_timelockCannotRebind() public {
        address v = address(new VaultStub());
        tlRunExpectRevert(
            address(sm),
            abi.encodeCall(StrategyManager.bindVault, (v)),
            abi.encodeWithSelector(StrategyManager.StrategyManager__VaultAlreadyBound.selector)
        );
    }

    // ================================================================== E2 setters (timelock)

    /// @notice `setSwapAdapter` and `setMinRecentreInterval` through the timelock, bounds enforced; nobody else.
    function test_e2Setters_viaTimelockOnly() public {
        address a = address(new MockSwapAdapter());
        tlRun(address(sm), abi.encodeCall(IStrategyManager.setSwapAdapter, (ISwapAdapter(a))));
        assertEq(address(sm.swapAdapter()), a);
        tlRun(address(sm), abi.encodeCall(StrategyManager.setMinRecentreInterval, (60)));
        assertEq(sm.minRecentreInterval(), 60);
        tlRunExpectRevert(
            address(sm),
            abi.encodeCall(StrategyManager.setMinRecentreInterval, (1 hours + 1)),
            abi.encodeWithSelector(IStrategyManager.StrategyManager__ParameterOutOfBounds.selector)
        );

        address[5] memory callers = [deployer, address(guardianContract), keeper, govMultisig, alice];
        for (uint256 i; i < callers.length; ++i) {
            assertCallUnauthorized(
                address(sm), abi.encodeCall(IStrategyManager.setSwapAdapter, (ISwapAdapter(a))), callers[i], ADMIN_ROLE
            );
            assertCallUnauthorized(
                address(sm), abi.encodeCall(StrategyManager.setMinRecentreInterval, (120)), callers[i], ADMIN_ROLE
            );
        }
    }

    /// @notice `recentre` is KEEPER_ROLE only (not the timelock, the Guardian or anyone else); `pokeEdge` is open.
    function test_recentre_keeperOnly_pokeEdgeOpen() public {
        RecentreParams memory rp = RecentreParams({minAmountOut: 0, swapData: "", deadline: block.timestamp});
        address[5] memory callers = [address(tl), deployer, address(guardianContract), govMultisig, alice];
        for (uint256 i; i < callers.length; ++i) {
            assertCallUnauthorized(
                address(sm), abi.encodeCall(IStrategyManager.recentre, (rp)), callers[i], Roles.KEEPER_ROLE
            );
        }
        vm.prank(alice);
        sm.pokeEdge();
    }

    // ================================================================== revokeKeeper (GUARDIAN_ROLE, revoke only)

    function test_revokeKeeper_guardianRevokes() public {
        vm.prank(address(guardianContract));
        sm.revokeKeeper(keeper);
        assertFalse(sm.hasRole(Roles.KEEPER_ROLE, keeper));
        recordRoleLogs();
        assertEq(holdersOf(address(sm), Roles.KEEPER_ROLE).length, 0);
    }

    function test_revokeKeeper_revertsForNonGuardian() public {
        bytes memory data = abi.encodeCall(IStrategyManager.revokeKeeper, (keeper));
        address[6] memory callers = [address(tl), deployer, keeper, govMultisig, guardianMultisig, alice];
        for (uint256 i; i < callers.length; ++i) {
            assertCallUnauthorized(address(sm), data, callers[i], Roles.GUARDIAN_ROLE);
        }
        assertTrue(sm.hasRole(Roles.KEEPER_ROLE, keeper));
    }

    /// @notice The Guardian contract can't grant KEEPER_ROLE: the role's admin stays DEFAULT_ADMIN_ROLE (timelock).
    function test_revokeKeeper_guardianCannotGrantKeeper() public {
        assertEq(sm.getRoleAdmin(Roles.KEEPER_ROLE), ADMIN_ROLE);
        assertCallUnauthorized(
            address(sm),
            abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, alice)),
            address(guardianContract),
            ADMIN_ROLE
        );
        // The timelock still can.
        tlRun(address(sm), abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, alice)));
        assertTrue(sm.hasRole(Roles.KEEPER_ROLE, alice));
    }

    /// @notice `revokeKeeper` never adds a holder and never touches any other role, whoever is named.
    function testFuzz_revokeKeeper_neverGrants(address who) public {
        vm.prank(address(guardianContract));
        sm.revokeKeeper(who);
        assertFalse(sm.hasRole(Roles.KEEPER_ROLE, who));
        recordRoleLogs();
        address[] memory keepers = holdersOf(address(sm), Roles.KEEPER_ROLE);
        assertEq(keepers.length, who == keeper ? 0 : 1);
        assertHandedOver(address(sm), deployer, address(tl));
        assertGuardianIsContractOnly(address(sm), address(guardianContract));
    }

    // ================================================================== helpers

    function _tlSetDeviation(uint256 bps) internal {
        RangeConfig memory c = defaultRangeConfig();
        c.maxPoolOracleDeviationBps = bps;
        tlRun(address(sm), abi.encodeCall(IStrategyManager.setRangeConfig, (c)));
    }
}
