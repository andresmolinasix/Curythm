// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {CompositeTrigger} from "../../src/CompositeTrigger.sol";
import {CounterMoveDiscount} from "../../src/CounterMoveDiscount.sol";
import {CuratedTimelock} from "../../src/CuratedTimelock.sol";
import {GapTrigger} from "../../src/GapTrigger.sol";
import {PriceOracle} from "../../src/PriceOracle.sol";
import {RiskEngine} from "../../src/RiskEngine.sol";
import {TimeWindowTrigger} from "../../src/TimeWindowTrigger.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {MockGuardian} from "../mocks/MockGuardian.sol";
import {CuratedHookFixtures} from "./CuratedHookFixtures.sol";
import {RoleMatrix} from "./RoleMatrix.sol";
import {TimelockOps} from "./TimelockOps.sol";

/// @title GovernanceFixtures — every built contract handed over to the CuratedTimelock (F2)
/// @notice Deploys the hook stack (CuratedHookFixtures), the real PriceOracle (3 signers, quorum 2), the four triggers,
///         the RiskEngine (bound to the hook) and a MockGuardian holding GUARDIAN_ROLE on the hook; then the
///         CuratedTimelock with the owner's values (2026-12-03, design/timelock.md §2): minDelay 48 h; proposer =
///         executor = `govMultisig`; cancellers = `govMultisig` + `guardianMultisig`; no admin (self-administered).
///         Then the S1 handover (design/roles.md §6): the deployer (this test) grants DEFAULT_ADMIN_ROLE to the timelock
///         on every contract and renounces.
abstract contract GovernanceFixtures is CuratedHookFixtures, RoleMatrix, TimelockOps {
    uint256 internal constant TL_DELAY = 48 hours;

    CuratedTimelock internal curatedTl;

    PriceOracle internal priceOracle;
    TimeWindowTrigger internal twTrigger;
    GapTrigger internal gapTrigger;
    CounterMoveDiscount internal cmTrigger;
    CompositeTrigger internal compTrigger;
    RiskEngine internal riskEngine;
    MockGuardian internal guardianContract;

    address internal deployer;
    address internal govMultisig = makeAddr("govMultisig");
    address internal guardianMultisig = makeAddr("guardianMultisig");
    address internal monitor = makeAddr("monitor");
    address internal reporter = makeAddr("hedgeReporter");
    address[3] internal signers;

    /// @dev Every built AccessControl contract (the timelock not included).
    address[7] internal targets;

    /// @notice One timelock-only call with arguments valid at setup.
    struct AdminCall {
        address target;
        bytes data;
    }

    function deployGovernance() internal {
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

        address[] memory proposers = new address[](1);
        proposers[0] = govMultisig;
        address[] memory executors = new address[](1);
        executors[0] = govMultisig;
        address[] memory cancellers = new address[](1);
        cancellers[0] = guardianMultisig;
        curatedTl = new CuratedTimelock(TL_DELAY, proposers, executors, cancellers);
        tl = curatedTl;
        tlProposer = govMultisig;
        tlExecutor = govMultisig;

        // S1: register, bind, grant, hand over, renounce.
        curatedHook.registerStrategyManager(address(strategy));
        riskEngine.bind(address(curatedHook), address(strategy), reporter);
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, address(guardianContract));
        for (uint256 i; i < targets.length; ++i) {
            handOver(targets[i], deployer, address(tl));
        }
        recordRoleLogs();
    }

    /// @dev Every DEFAULT_ADMIN_ROLE-only function of the built contracts, with arguments valid at setup.
    ///      One-time calls (`registerStrategyManager`, `bind`) and the hook's risk levers (admin or guardian) excluded.
    function adminCalls() internal view returns (AdminCall[] memory c) {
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
        c[n++] = AdminCall(address(curatedHook), abi.encodeCall(ICuratedHook.setConfig, (defaultHookConfig())));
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
}
