// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {CounterMoveDiscount} from "../../src/CounterMoveDiscount.sol";
import {CuratedHook} from "../../src/CuratedHook.sol";
import {GapTrigger} from "../../src/GapTrigger.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {RiskEngine} from "../../src/RiskEngine.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {Position, SwapRecord} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockGuardian} from "../mocks/MockGuardian.sol";
import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";
import {RoleMatrix} from "../utils/RoleMatrix.sol";

/// @notice F1: the role matrix of design/roles.md against every contract built so far (hook, oracle, four triggers,
///         RiskEngine), after the S1 handover: deploy with admin = this test (the deployer), register, bind, grant
///         GUARDIAN_ROLE on the hook to the Guardian contract (MockGuardian until F3), hand admin to the timelock and
///         renounce. The strategy, vault, hedge reporter and Guardian (lanes E, F3/F4) run the same `RoleMatrix`
///         checks in their own tests.
contract RolesTest is CuratedHookFixtures, RoleMatrix {
    PriceOracle internal priceOracle;
    TimeWindowTrigger internal twTrigger;
    GapTrigger internal gapTrigger;
    CounterMoveDiscount internal cmTrigger;
    CompositeTrigger internal compTrigger;
    RiskEngine internal riskEngine;
    MockGuardian internal guardianContract;

    address internal deployer;
    address internal timelock = makeAddr("timelock");
    address internal monitor = makeAddr("monitor");
    address internal reporter = makeAddr("hedgeReporter");
    address[3] internal signers;

    /// @dev Every built AccessControl contract.
    address[7] internal targets;

    /// @notice One timelock-only call with valid arguments (succeeds for the timelock).
    struct AdminCall {
        address target;
        bytes data;
    }

    function setUp() public {
        deployer = address(this);
        vm.recordLogs();

        deployCuratedHookStack();
        signers = [makeAddr("signer1"), makeAddr("signer2"), makeAddr("signer3")];
        address[] memory s = new address[](3);
        for (uint256 i; i < 3; ++i) {
            s[i] = signers[i];
        }
        priceOracle = new PriceOracle(deployer, s, 2);
        twTrigger = new TimeWindowTrigger(deployer, 12, 5, 2e18);
        gapTrigger = new GapTrigger(deployer, 3000, 0, 2e18);
        cmTrigger = new CounterMoveDiscount(deployer);
        compTrigger = new CompositeTrigger(deployer, 3000, 0);
        riskEngine = new RiskEngine(deployer, 0.5e18, 330);
        guardianContract = new MockGuardian();

        targets = [
            address(curatedHook),
            address(priceOracle),
            address(twTrigger),
            address(gapTrigger),
            address(cmTrigger),
            address(compTrigger),
            address(riskEngine)
        ];

        // S1: register, bind, grant, hand over, renounce.
        curatedHook.registerStrategyManager(address(strategy));
        riskEngine.bind(address(curatedHook), address(strategy), reporter);
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, address(guardianContract));
        for (uint256 i; i < targets.length; ++i) {
            handOver(targets[i], deployer, timelock);
        }
        recordRoleLogs();
    }

    // ================================================================== role ids

    function test_roleIds_pinnedDistinctNonZero() public pure {
        assertEq(Roles.GUARDIAN_ROLE, keccak256("CURATED_GUARDIAN_ROLE"));
        assertEq(Roles.KEEPER_ROLE, keccak256("CURATED_KEEPER_ROLE"));
        assertEq(Roles.MONITOR_ROLE, keccak256("CURATED_MONITOR_ROLE"));
        assertEq(Roles.ORACLE_SIGNER_ROLE, keccak256("CURATED_ORACLE_SIGNER_ROLE"));
        assertEq(Roles.HEDGE_REPORTER_ROLE, keccak256("CURATED_HEDGE_REPORTER_ROLE"));
        bytes32[6] memory r = allRoles();
        for (uint256 i = 1; i < r.length; ++i) {
            assertTrue(r[i] != bytes32(0), "non-zero");
            for (uint256 j; j < i; ++j) {
                assertTrue(r[i] != r[j], "distinct");
            }
        }
    }

    // ================================================================== handover (S1 step 7)

    function test_handover_everyContract() public view {
        for (uint256 i; i < targets.length; ++i) {
            assertHandedOver(targets[i], deployer, timelock);
        }
    }

    function test_handover_oracleEnumerableAgrees() public view {
        assertEq(priceOracle.getRoleMemberCount(ADMIN_ROLE), 1);
        assertEq(priceOracle.getRoleMember(ADMIN_ROLE, 0), timelock);
        assertEq(priceOracle.getRoleMemberCount(Roles.ORACLE_SIGNER_ROLE), 3);
        address[] memory h = holdersOf(address(priceOracle), Roles.ORACLE_SIGNER_ROLE);
        assertEq(h.length, 3, "events agree with the enumerable set");
    }

    function test_handover_deployerLockedOut() public {
        AdminCall[] memory calls = _adminCalls();
        for (uint256 i; i < calls.length; ++i) {
            assertCallUnauthorized(calls[i].target, calls[i].data, deployer, ADMIN_ROLE);
        }
    }

    function test_handover_timelockCanCallEverySetter() public {
        AdminCall[] memory calls = _adminCalls();
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(timelock);
            (bool ok, bytes memory ret) = calls[i].target.call(calls[i].data);
            if (!ok) emit log_named_bytes("revert data", ret);
            assertTrue(ok, string.concat("timelock call failed: index ", vm.toString(i)));
        }
    }

    // ================================================================== guardian (owner decision 1)

    function test_guardianOnHook_isContractOnly() public view {
        assertGuardianIsContractOnly(address(curatedHook), address(guardianContract));
        for (uint256 i = 1; i < targets.length; ++i) {
            assertEq(holdersOf(targets[i], Roles.GUARDIAN_ROLE).length, 0, "no guardian on non-target contracts");
        }
    }

    /// @notice The Guardian contract can tighten both hook levers; the timelock can relax them. Holds before and after
    ///         D5. (Until D5, the hook's own tests cover "guardian cannot relax"; D5 replaces that rule, see below.)
    function test_hook_guardianTightens() public {
        vm.startPrank(address(guardianContract));
        curatedHook.setSurchargePaused(true);
        curatedHook.setMaxMultiplier(1.5e18);
        vm.stopPrank();
        assertTrue(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 1.5e18);

        vm.startPrank(timelock);
        curatedHook.setSurchargePaused(false);
        curatedHook.setMaxMultiplier(2e18);
        vm.stopPrank();
        assertFalse(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
    }

    /// @notice Post-D5 rule (design/changes/F1.md §2.3, H-a, approved 2026-12-03): the Guardian contract may also
    ///         relax (unpause, raise k within bounds); provenance is enforced in the Guardian, not the hook.
    ///         SKIPPED until D5 merges (F1 follow-up: remove the skip).
    function test_hook_guardianRelaxes_postD5() public {
        vm.skip(true);
        vm.startPrank(address(guardianContract));
        curatedHook.setSurchargePaused(true);
        curatedHook.setMaxMultiplier(1.5e18);
        curatedHook.setSurchargePaused(false);
        curatedHook.setMaxMultiplier(2e18);
        vm.stopPrank();
        assertFalse(curatedHook.surchargePaused());
        assertEq(curatedHook.config().maxMultiplierWad, 2e18);
    }

    /// @notice Post-D5 rule: the Guardian contract may set any multiplier in [1e18, 2e18], whatever the current cap;
    ///         outside the bounds → ParameterOutOfBounds. SKIPPED until D5 merges (F1 follow-up).
    function testFuzz_hook_guardianMultiplier_postD5(uint256 current, uint256 next) public {
        vm.skip(true);
        current = bound(current, 1e18, 2e18);
        vm.prank(timelock);
        curatedHook.setMaxMultiplier(current);

        bool inBounds = next >= 1e18 && next <= 2e18;
        if (!inBounds) vm.expectRevert(ICuratedHook.CuratedHook__ParameterOutOfBounds.selector);
        vm.prank(address(guardianContract));
        curatedHook.setMaxMultiplier(next);
        if (inBounds) assertEq(curatedHook.config().maxMultiplierWad, next);
    }

    /// @notice A non-guardian, non-admin caller is rejected on both risk levers with GUARDIAN_ROLE named.
    function testFuzz_hook_riskLevers_rejectOthers(address caller, bool paused) public {
        vm.assume(caller != timelock && caller != address(guardianContract));
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        vm.prank(caller);
        curatedHook.setSurchargePaused(paused);
        expectUnauthorized(caller, Roles.GUARDIAN_ROLE);
        vm.prank(caller);
        curatedHook.setMaxMultiplier(1e18);
    }

    // ================================================================== RoleMatrix detects violations

    function test_matrix_detectsEoaGuardian() public {
        address eoa = makeAddr("guardianMultisig");
        vm.prank(timelock);
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, eoa);
        recordRoleLogs();
        assertFalse(isGuardianContractOnly(address(curatedHook), address(guardianContract)));

        vm.prank(timelock);
        curatedHook.revokeRole(Roles.GUARDIAN_ROLE, eoa);
        recordRoleLogs();
        assertTrue(isGuardianContractOnly(address(curatedHook), address(guardianContract)));
    }

    function test_matrix_detectsGuardianWithoutCode() public {
        address eoa = makeAddr("guardianEoa");
        vm.startPrank(timelock);
        curatedHook.revokeRole(Roles.GUARDIAN_ROLE, address(guardianContract));
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, eoa);
        vm.stopPrank();
        recordRoleLogs();
        assertFalse(isGuardianContractOnly(address(curatedHook), eoa), "holder without code");
        assertFalse(isGuardianContractOnly(address(curatedHook), address(guardianContract)), "not a holder");
    }

    function test_matrix_detectsNoGuardian() public {
        vm.prank(timelock);
        curatedHook.revokeRole(Roles.GUARDIAN_ROLE, address(guardianContract));
        recordRoleLogs();
        assertFalse(isGuardianContractOnly(address(curatedHook), address(guardianContract)));
    }

    function test_matrix_detectsSecondAdmin() public {
        address second = makeAddr("secondAdmin");
        for (uint256 i; i < targets.length; ++i) {
            vm.prank(timelock);
            IAccessControl(targets[i]).grantRole(ADMIN_ROLE, second);
        }
        recordRoleLogs();
        for (uint256 i; i < targets.length; ++i) {
            assertFalse(isSoleAdmin(targets[i], timelock));
        }
    }

    function test_matrix_detectsDeployerNotRenounced() public {
        PriceOracle o = _freshOracle();
        vm.prank(deployer);
        o.grantRole(ADMIN_ROLE, timelock);
        recordRoleLogs();
        assertFalse(isSoleAdmin(address(o), timelock));
        assertFalse(holdsNoRole(address(o), deployer));
        vm.prank(deployer);
        o.renounceRole(ADMIN_ROLE, deployer);
        recordRoleLogs();
        assertTrue(isSoleAdmin(address(o), timelock));
        assertTrue(holdsNoRole(address(o), deployer));
    }

    function test_matrix_holdersReplay_grantRevokeRegrant() public {
        address a = makeAddr("a");
        address b = makeAddr("b");
        vm.startPrank(timelock);
        curatedHook.grantRole(Roles.KEEPER_ROLE, a);
        curatedHook.grantRole(Roles.KEEPER_ROLE, b);
        curatedHook.grantRole(Roles.KEEPER_ROLE, a); // no event: already held
        curatedHook.revokeRole(Roles.KEEPER_ROLE, a);
        curatedHook.revokeRole(Roles.KEEPER_ROLE, a); // no event: not held
        vm.stopPrank();
        recordRoleLogs();
        address[] memory h = holdersOf(address(curatedHook), Roles.KEEPER_ROLE);
        assertEq(h.length, 1);
        assertEq(h[0], b);

        vm.prank(timelock);
        curatedHook.grantRole(Roles.KEEPER_ROLE, a);
        recordRoleLogs();
        assertEq(holdersOf(address(curatedHook), Roles.KEEPER_ROLE).length, 2);
        // Same role on another contract is a separate set.
        assertEq(holdersOf(address(priceOracle), Roles.KEEPER_ROLE).length, 0);
    }

    /// @notice The event replay equals `hasRole` for any sequence of grants and revokes.
    function testFuzz_matrix_holdersReplayMatchesHasRole(uint256 ops) public {
        address[4] memory accts = [makeAddr("k0"), makeAddr("k1"), makeAddr("k2"), makeAddr("k3")];
        vm.startPrank(timelock);
        for (uint256 i; i < 16; ++i) {
            address acct = accts[(ops >> (i * 3)) & 3];
            if ((ops >> (i * 3 + 2)) & 1 == 1) curatedHook.grantRole(Roles.KEEPER_ROLE, acct);
            else curatedHook.revokeRole(Roles.KEEPER_ROLE, acct);
        }
        vm.stopPrank();
        recordRoleLogs();
        address[] memory h = holdersOf(address(curatedHook), Roles.KEEPER_ROLE);
        uint256 held;
        for (uint256 i; i < accts.length; ++i) {
            bool has = curatedHook.hasRole(Roles.KEEPER_ROLE, accts[i]);
            bool inSet;
            for (uint256 j; j < h.length; ++j) {
                if (h[j] == accts[i]) inSet = true;
            }
            assertEq(has, inSet);
            if (has) ++held;
        }
        assertEq(h.length, held);
    }

    // ================================================================== timelock-only setters

    /// @notice Every timelock setter rejects every non-admin caller with AccessControlUnauthorizedAccount(caller, 0x00).
    function testFuzz_adminSetters_rejectNonAdmin(address caller) public {
        vm.assume(caller != timelock);
        _assertAllAdminCallsUnauthorized(caller);
    }

    /// @notice The same for each holder of another role: the Guardian contract, a keeper, the monitor, a signer and
    ///         the hedge reporter (none of them is an admin anywhere).
    function test_adminSetters_rejectEveryRoleHolder() public {
        vm.prank(timelock);
        curatedHook.grantRole(Roles.KEEPER_ROLE, keeper);
        address[6] memory holders = [address(guardianContract), keeper, monitor, signers[0], reporter, deployer];
        for (uint256 i; i < holders.length; ++i) {
            _assertAllAdminCallsUnauthorized(holders[i]);
        }
    }

    /// @notice One-time admin calls: unauthorized for others, and already consumed in S1 even for the timelock.
    function test_onceOnlyAdminCalls() public {
        expectUnauthorized(alice, ADMIN_ROLE);
        vm.prank(alice);
        curatedHook.registerStrategyManager(alice);
        expectUnauthorized(alice, ADMIN_ROLE);
        vm.prank(alice);
        riskEngine.bind(alice, alice, alice);

        vm.startPrank(timelock);
        vm.expectRevert(ICuratedHook.CuratedHook__StrategyAlreadyRegistered.selector);
        curatedHook.registerStrategyManager(alice);
        vm.expectRevert(RiskEngine.RiskEngine__AlreadyBound.selector);
        riskEngine.bind(alice, alice, alice);
        vm.stopPrank();
    }

    // ================================================================== role management

    /// @notice No holder of a non-admin role (nor anyone else) can grant or revoke any role on any contract.
    function testFuzz_noRoleCanGrantOrRevoke(address caller, uint8 roleIdx, address account) public {
        vm.assume(caller != timelock);
        bytes32 role = allRoles()[roleIdx % 6];
        for (uint256 i; i < targets.length; ++i) {
            expectUnauthorized(caller, ADMIN_ROLE);
            vm.prank(caller);
            IAccessControl(targets[i]).grantRole(role, account);
            expectUnauthorized(caller, ADMIN_ROLE);
            vm.prank(caller);
            IAccessControl(targets[i]).revokeRole(role, account);
        }
    }

    function test_guardianContractCannotGrantItselfMore() public {
        expectUnauthorized(address(guardianContract), ADMIN_ROLE);
        vm.prank(address(guardianContract));
        curatedHook.grantRole(ADMIN_ROLE, address(guardianContract));
        expectUnauthorized(address(guardianContract), ADMIN_ROLE);
        vm.prank(address(guardianContract));
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, alice);
    }

    /// @notice renounceRole only ever removes the caller's own role.
    function testFuzz_renounce_onlySelf(address caller, address account) public {
        vm.assume(caller != account);
        vm.expectRevert(IAccessControl.AccessControlBadConfirmation.selector);
        vm.prank(caller);
        curatedHook.renounceRole(ADMIN_ROLE, account);
    }

    // ================================================================== oracle signers

    function test_oracle_signerCannotManageSigners() public {
        expectUnauthorized(signers[0], ADMIN_ROLE);
        vm.prank(signers[0]);
        priceOracle.grantRole(Roles.ORACLE_SIGNER_ROLE, alice);
        expectUnauthorized(signers[0], ADMIN_ROLE);
        vm.prank(signers[0]);
        priceOracle.revokeRole(Roles.ORACLE_SIGNER_ROLE, signers[1]);
    }

    /// @notice q = 2, M = 3. Adding a 4th signer would break 2·q > M; raising q first allows it.
    function test_oracle_grantSigner_keepsMajority() public {
        vm.startPrank(timelock);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        priceOracle.grantRole(Roles.ORACLE_SIGNER_ROLE, alice);
        priceOracle.setQuorum(3);
        priceOracle.grantRole(Roles.ORACLE_SIGNER_ROLE, alice);
        vm.stopPrank();
        assertEq(priceOracle.signerCount(), 4);
    }

    /// @notice q = 2, M = 3. Removing two signers (revoke or renounce) would leave q > M.
    function test_oracle_removeSigner_keepsQuorumReachable() public {
        vm.prank(timelock);
        priceOracle.revokeRole(Roles.ORACLE_SIGNER_ROLE, signers[0]);
        vm.prank(timelock);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        priceOracle.revokeRole(Roles.ORACLE_SIGNER_ROLE, signers[1]);
        vm.prank(signers[1]);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        priceOracle.renounceRole(Roles.ORACLE_SIGNER_ROLE, signers[1]);
        assertEq(priceOracle.signerCount(), 2);
    }

    // ================================================================== RiskEngine bindings (addresses, not roles)

    /// @notice The RiskEngine's write paths are bound to fixed addresses; no role (not even the timelock) opens them.
    function testFuzz_riskEngine_boundCallersOnly(address caller) public {
        SwapRecord memory rec;
        Position memory pos;
        if (caller != address(curatedHook)) {
            vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotHook.selector, caller));
            vm.prank(caller);
            riskEngine.recordSwap(rec);
        }
        if (caller != address(strategy)) {
            vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotStrategyManager.selector, caller));
            vm.prank(caller);
            riskEngine.setPosition(pos, 0);
        }
        if (caller != reporter) {
            vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotHedgeReporter.selector, caller));
            vm.prank(caller);
            riskEngine.setHedgePosition(0);
        }
    }

    function test_riskEngine_timelockIsNotABoundCaller() public {
        SwapRecord memory rec;
        vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotHook.selector, timelock));
        vm.prank(timelock);
        riskEngine.recordSwap(rec);
        assertEq(riskEngine.hook(), address(curatedHook));
        assertEq(riskEngine.strategyManager(), address(strategy));
        assertEq(riskEngine.hedgeReporter(), reporter);
    }

    // ================================================================== helpers

    /// @dev Every DEFAULT_ADMIN_ROLE-only function of the built contracts, with arguments valid for the timelock.
    ///      One-time calls (`registerStrategyManager`, `bind`) are in `test_onceOnlyAdminCalls`; the hook's risk
    ///      levers (admin or guardian) in the guardian tests.
    function _adminCalls() internal view returns (AdminCall[] memory c) {
        c = new AdminCall[](25);
        uint256 n;
        // CuratedHook
        c[n++] =
            AdminCall(address(curatedHook), abi.encodeCall(ICuratedHook.setOracle, (IPriceOracle(address(oracle)))));
        c[n++] = AdminCall(
            address(curatedHook), abi.encodeCall(ICuratedHook.setTrigger, (IToxicityTrigger(address(twTrigger))))
        );
        c[n++] = AdminCall(
            address(curatedHook), abi.encodeCall(ICuratedHook.setRiskEngine, (IRiskEngine(address(mockRisk))))
        );
        c[n++] = AdminCall(address(curatedHook), abi.encodeCall(ICuratedHook.setConfig, (budgetHookConfig())));
        // PriceOracle
        c[n++] = AdminCall(address(priceOracle), abi.encodeCall(PriceOracle.setQuorum, (2)));
        c[n++] = AdminCall(address(priceOracle), abi.encodeCall(PriceOracle.setMaxChangeBps, (150)));
        c[n++] = AdminCall(address(priceOracle), abi.encodeCall(PriceOracle.setMaxFutureDrift, (1)));
        c[n++] = AdminCall(address(priceOracle), abi.encodeCall(PriceOracle.setMaxUpdateAge, (60)));
        c[n++] = AdminCall(address(priceOracle), abi.encodeCall(PriceOracle.setRecoveryRateBps, (5)));
        // TimeWindowTrigger
        c[n++] = AdminCall(address(twTrigger), abi.encodeCall(TimeWindowTrigger.setWindow, (12)));
        c[n++] = AdminCall(address(twTrigger), abi.encodeCall(TimeWindowTrigger.setMoveBps, (5)));
        c[n++] = AdminCall(address(twTrigger), abi.encodeCall(TimeWindowTrigger.setMultiplier, (2e18)));
        // GapTrigger
        c[n++] = AdminCall(address(gapTrigger), abi.encodeCall(GapTrigger.setDelta, (0)));
        c[n++] = AdminCall(address(gapTrigger), abi.encodeCall(GapTrigger.setMultiplier, (2e18)));
        // CounterMoveDiscount
        c[n++] = AdminCall(address(cmTrigger), abi.encodeCall(CounterMoveDiscount.setEnabled, (true)));
        c[n++] = AdminCall(address(cmTrigger), abi.encodeCall(CounterMoveDiscount.setWindow, (12)));
        c[n++] = AdminCall(address(cmTrigger), abi.encodeCall(CounterMoveDiscount.setMoveBps, (5)));
        c[n++] = AdminCall(address(cmTrigger), abi.encodeCall(CounterMoveDiscount.setDiscount, (1e18)));
        // CompositeTrigger
        c[n++] =
            AdminCall(address(compTrigger), abi.encodeCall(CompositeTrigger.setTimeWindowRule, (true, 12, 5, 2e18)));
        c[n++] = AdminCall(address(compTrigger), abi.encodeCall(CompositeTrigger.setGapRule, (false, 0, 2e18)));
        c[n++] =
            AdminCall(address(compTrigger), abi.encodeCall(CompositeTrigger.setCounterMoveRule, (false, 12, 5, 1e18)));
        // RiskEngine
        c[n++] = AdminCall(address(riskEngine), abi.encodeCall(RiskEngine.setHedgeBand, (0.5e18)));
        c[n++] = AdminCall(address(riskEngine), abi.encodeCall(RiskEngine.setOracleAlertAge, (330)));
        // Role management (admin of every role is DEFAULT_ADMIN_ROLE)
        c[n++] = AdminCall(address(curatedHook), abi.encodeCall(IAccessControl.grantRole, (Roles.KEEPER_ROLE, bob)));
        c[n++] = AdminCall(address(curatedHook), abi.encodeCall(IAccessControl.revokeRole, (Roles.KEEPER_ROLE, bob)));
        assert(n == c.length);
    }

    function _assertAllAdminCallsUnauthorized(address caller) internal {
        AdminCall[] memory calls = _adminCalls();
        for (uint256 i; i < calls.length; ++i) {
            assertCallUnauthorized(calls[i].target, calls[i].data, caller, ADMIN_ROLE);
        }
    }

    function _freshOracle() internal returns (PriceOracle o) {
        address[] memory s = new address[](1);
        s[0] = signers[0];
        o = new PriceOracle(deployer, s, 1);
    }
}
