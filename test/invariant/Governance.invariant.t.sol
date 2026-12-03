// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import {CuratedTimelock} from "../../src/CuratedTimelock.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {GovernanceFixtures} from "../utils/GovernanceFixtures.sol";

/// @notice Random actors try every route to two parameters (TimeWindowTrigger W, PriceOracle maxChangeBps), to the
///         admin role and to the timelock's delay: direct setter calls, direct role grants, and schedule / execute /
///         cancel / warp through the timelock. Ghost state records what each executed operation set.
contract GovernanceHandler is Test {
    CuratedTimelock internal immutable tl;
    TimeWindowTrigger internal immutable tw;
    PriceOracle internal immutable oracle;
    address[] internal actors;

    struct PendingOp {
        address target;
        bytes data;
        bytes32 salt;
        uint8 kind; // 0 = W, 1 = maxChangeBps, 2 = updateDelay, 3 = grant admin on tw
        uint256 value;
        uint256 scheduledAt;
        uint256 delayAtSchedule;
    }

    PendingOp[] internal ops;
    uint256 internal saltNonce;

    // ghosts
    uint256 public ghostW = 12;
    uint256 public ghostMaxChange = 150;
    uint256 public ghostDelay;
    uint256 public directSuccesses; // a setter or role call by a NON-admin that succeeded outside the timelock
    uint256 public earlyExecutions; // an op executed before scheduledAt + its delay
    uint256 public executedByNonExecutor;
    uint256 public scheduledByNonProposer;
    uint256 public executions;
    address public extraAdmin; // set when a grant-admin op executes

    constructor(CuratedTimelock tl_, TimeWindowTrigger tw_, PriceOracle oracle_, address[] memory actors_) {
        tl = tl_;
        tw = tw_;
        oracle = oracle_;
        actors = actors_;
        ghostDelay = tl_.getMinDelay();
    }

    // ------------------------------------------------------------------ direct routes
    // A direct call may only succeed for an actor that already holds DEFAULT_ADMIN_ROLE on the target, which it can
    // only have obtained through an executed (delayed) grant operation (kind 3). Such legitimate changes update the
    // ghosts; any other success counts as a bypass.

    function directSet(uint256 actorSeed, uint256 which, uint256 value) external {
        address a = _actor(actorSeed);
        bool onTw = which % 2 == 0;
        uint256 v = onTw ? _w(value) : bound(value, 10, 10_000);
        bytes memory data =
            onTw ? abi.encodeCall(TimeWindowTrigger.setWindow, (v)) : abi.encodeCall(PriceOracle.setMaxChangeBps, (v));
        address target = onTw ? address(tw) : address(oracle);
        bool wasAdmin = IAccessControl(target).hasRole(bytes32(0), a);
        vm.prank(a);
        (bool ok,) = target.call(data);
        if (!ok) return;
        if (!wasAdmin) ++directSuccesses;
        else if (onTw) ghostW = v;
        else ghostMaxChange = v;
    }

    function directGrant(uint256 actorSeed, uint256 which, uint256 roleSeed) external {
        address a = _actor(actorSeed);
        bytes32[3] memory roles = [bytes32(0), Roles.GUARDIAN_ROLE, tl.PROPOSER_ROLE()];
        address target = which % 2 == 0 ? address(tw) : address(tl);
        bool wasAdmin = IAccessControl(target).hasRole(bytes32(0), a);
        vm.prank(a);
        (bool ok,) = target.call(abi.encodeCall(IAccessControl.grantRole, (roles[roleSeed % 3], a)));
        if (ok && !wasAdmin) ++directSuccesses;
    }

    function directUpdateDelay(uint256 actorSeed, uint256 d) external {
        vm.prank(_actor(actorSeed));
        (bool ok,) = address(tl).call(abi.encodeCall(TimelockController.updateDelay, (d)));
        if (ok) ++directSuccesses;
    }

    // ------------------------------------------------------------------ timelock routes

    function schedule(uint256 actorSeed, uint256 kind, uint256 value, uint256 extraDelay) external {
        address a = _actor(actorSeed);
        kind = kind % 4;
        PendingOp memory op;
        op.kind = uint8(kind);
        if (kind == 0) {
            op.value = _w(value);
            (op.target, op.data) = (address(tw), abi.encodeCall(TimeWindowTrigger.setWindow, (op.value)));
        } else if (kind == 1) {
            op.value = bound(value, 0, 20_000); // in and out of [10, 10_000]
            (op.target, op.data) = (address(oracle), abi.encodeCall(PriceOracle.setMaxChangeBps, (op.value)));
        } else if (kind == 2) {
            op.value = bound(value, 0, 30 days); // in and out of [48 h, 14 d]
            (op.target, op.data) = (address(tl), abi.encodeCall(TimelockController.updateDelay, (op.value)));
        } else {
            op.value = uint256(uint160(a));
            (op.target, op.data) = (address(tw), abi.encodeCall(IAccessControl.grantRole, (bytes32(0), a)));
        }
        op.salt = bytes32(++saltNonce);
        uint256 delay = tl.getMinDelay() + bound(extraDelay, 0, 1 days);
        vm.prank(a);
        (bool ok,) = address(tl)
            .call(abi.encodeCall(TimelockController.schedule, (op.target, 0, op.data, bytes32(0), op.salt, delay)));
        if (!ok) return;
        if (!tl.hasRole(tl.PROPOSER_ROLE(), a)) ++scheduledByNonProposer;
        op.scheduledAt = block.timestamp;
        op.delayAtSchedule = delay;
        ops.push(op);
    }

    function execute(uint256 actorSeed, uint256 opSeed) external {
        if (ops.length == 0) return;
        PendingOp memory op = ops[opSeed % ops.length];
        address a = _actor(actorSeed);
        vm.prank(a);
        (bool ok,) =
            address(tl).call(abi.encodeCall(TimelockController.execute, (op.target, 0, op.data, bytes32(0), op.salt)));
        if (!ok) return;
        ++executions;
        if (!tl.hasRole(tl.EXECUTOR_ROLE(), a)) ++executedByNonExecutor;
        if (block.timestamp < op.scheduledAt + op.delayAtSchedule) ++earlyExecutions;
        if (op.kind == 0) ghostW = op.value;
        else if (op.kind == 1) ghostMaxChange = op.value;
        else if (op.kind == 2) ghostDelay = op.value;
        else extraAdmin = address(uint160(op.value));
    }

    function cancel(uint256 actorSeed, uint256 opSeed) external {
        if (ops.length == 0) return;
        PendingOp memory op = ops[opSeed % ops.length];
        bytes32 id = tl.hashOperation(op.target, 0, op.data, bytes32(0), op.salt);
        vm.prank(_actor(actorSeed));
        (bool ok,) = address(tl).call(abi.encodeCall(TimelockController.cancel, (id)));
        ok; // cancelling is allowed for cancellers; state is checked through the ghosts
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 0, 3 days));
    }

    // ------------------------------------------------------------------ helpers

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function actorAt(uint256 i) external view returns (address) {
        return actors[i];
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _w(uint256 seed) internal pure returns (uint256) {
        uint256[4] memory ws = [uint256(1), 2, 5, 12];
        return ws[seed % 4];
    }
}

/// @notice F2 governance invariants with the owner's role set: the governance multisig (proposer, executor,
///         canceller) and the guardian multisig (canceller only) as separate addresses, plus the Guardian contract,
///         the monitor, a keeper, a signer, the deployer and a stranger.
contract GovernanceInvariantTest is GovernanceFixtures {
    GovernanceHandler internal handler;

    function setUp() public {
        deployGovernance();
        address[] memory actors = new address[](8);
        actors[0] = govMultisig;
        actors[1] = guardianMultisig;
        actors[2] = address(guardianContract);
        actors[3] = monitor;
        actors[4] = keeper;
        actors[5] = signers[0];
        actors[6] = deployer;
        actors[7] = makeAddr("stranger");
        handler = new GovernanceHandler(curatedTl, twTrigger, priceOracle, actors);
        targetContract(address(handler));
    }

    /// @notice Parameters only ever hold the value of the last executed operation (or their initial value).
    function invariant_paramsOnlyChangeThroughExecutedOps() public view {
        assertEq(twTrigger.window(), handler.ghostW());
        assertEq(priceOracle.maxChangeBps(), handler.ghostMaxChange());
        assertEq(curatedTl.getMinDelay(), handler.ghostDelay());
    }

    function invariant_noDirectRouteSucceeds() public view {
        assertEq(handler.directSuccesses(), 0);
    }

    function invariant_executionsRespectDelayAndRoles() public view {
        assertEq(handler.earlyExecutions(), 0);
        assertEq(handler.executedByNonExecutor(), 0);
        assertEq(handler.scheduledByNonProposer(), 0);
    }

    function invariant_delayWithinBounds() public view {
        uint256 d = curatedTl.getMinDelay();
        assertGe(d, curatedTl.MIN_DELAY());
        assertLe(d, curatedTl.MAX_DELAY());
    }

    /// @notice The timelock stays admin everywhere; no actor becomes admin except through an executed grant op.
    function invariant_adminOnlyTimelockOrExecutedGrant() public view {
        assertTrue(twTrigger.hasRole(ADMIN_ROLE, address(curatedTl)));
        assertTrue(priceOracle.hasRole(ADMIN_ROLE, address(curatedTl)));
        assertTrue(curatedTl.hasRole(ADMIN_ROLE, address(curatedTl)));
        for (uint256 i; i < handler.actorCount(); ++i) {
            address a = handler.actorAt(i);
            assertFalse(priceOracle.hasRole(ADMIN_ROLE, a));
            assertFalse(curatedTl.hasRole(ADMIN_ROLE, a));
            if (a != handler.extraAdmin()) assertFalse(twTrigger.hasRole(ADMIN_ROLE, a));
        }
    }

    /// @notice The guardian multisig never gains proposer or executor rights.
    function invariant_guardianMultisigCancelOnly() public view {
        assertFalse(curatedTl.hasRole(curatedTl.PROPOSER_ROLE(), guardianMultisig));
        assertFalse(curatedTl.hasRole(curatedTl.EXECUTOR_ROLE(), guardianMultisig));
        assertTrue(curatedTl.hasRole(curatedTl.CANCELLER_ROLE(), guardianMultisig));
    }
}
