// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {
    KILL_DEPOSITS_PAUSED,
    KILL_K_REDUCED,
    KILL_NORMAL,
    LastMove,
    ORACLE_READ_RETURN_LENGTH,
    OracleState,
    REQUEST_CLAIMABLE,
    REQUEST_CLAIMED,
    REQUEST_PENDING,
    RISK_RECORD_RETURN_LENGTH,
    RiskUpdate,
    SwapRecord,
    TRIGGER_RETURN_LENGTH,
    WAD
} from "../../src/interfaces/CuratedTypes.sol";
import {IGuardian} from "../../src/interfaces/IGuardian.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {IStrategyManager} from "../../src/interfaces/IStrategyManager.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {MockCuratedVault} from "../mocks/MockCuratedVault.sol";
import {MockGuardian} from "../mocks/MockGuardian.sol";
import {MockPriceOracle} from "../mocks/MockPriceOracle.sol";
import {MockRiskEngine} from "../mocks/MockRiskEngine.sol";
import {MockStrategyManager} from "../mocks/MockStrategyManager.sol";
import {MockToxicityTrigger} from "../mocks/MockToxicityTrigger.sol";

/// @notice T0.2: the fail-open wire format holds, and the mocks reproduce every failure the hook must survive.
contract WireFormatTest is Test {
    uint256 internal constant GAS_CAP = 50_000;
    /// @dev The mock stores the whole SwapRecord (~8 cold slots); the real RiskEngine's budget is set in D4/C2.
    uint256 internal constant RISK_GAS_CAP = 300_000;

    MockPriceOracle internal oracle;
    MockToxicityTrigger internal trigger;
    MockRiskEngine internal risk;
    uint256 internal _cap;

    function setUp() public {
        vm.warp(1_800_000_000);
        oracle = new MockPriceOracle();
        trigger = new MockToxicityTrigger();
        risk = new MockRiskEngine();
        oracle.setPrice(3000e18, block.timestamp);
        oracle.setLastMove(block.timestamp - 3, 1, 7);
    }

    // ------------------------------------------------------------------ lengths

    function test_wireLengthsMatchConstants() public pure {
        OracleState memory s;
        RiskUpdate memory u;
        assertEq(abi.encode(s).length, ORACLE_READ_RETURN_LENGTH, "OracleState");
        assertEq(abi.encode(uint256(0)).length, TRIGGER_RETURN_LENGTH, "multiplier");
        assertEq(abi.encode(u).length, RISK_RECORD_RETURN_LENGTH, "RiskUpdate");
    }

    /// @dev Full-width fields: ANY payload of the right length decodes without reverting.
    function testFuzz_anyOracleSizedPayloadDecodes(bytes32[5] memory words) public pure {
        bytes memory payload = abi.encodePacked(words);
        assertEq(payload.length, ORACLE_READ_RETURN_LENGTH);
        OracleState memory s = abi.decode(payload, (OracleState));
        assertEq(bytes32(s.price), words[0]);
        assertEq(bytes32(uint256(s.lastMove.direction)), words[3]);
    }

    function testFuzz_anyRiskSizedPayloadDecodes(bytes32[6] memory words) public pure {
        RiskUpdate memory u = abi.decode(abi.encodePacked(words), (RiskUpdate));
        assertEq(bytes32(u.flags), words[5]);
    }

    function testFuzz_anyTriggerSizedPayloadDecodes(bytes32 word) public pure {
        assertEq(bytes32(abi.decode(abi.encodePacked(word), (uint256))), word);
    }

    // ------------------------------------------------------------------ failure modes as seen by a capped staticcall

    function test_oracleFailureModes() public {
        bytes memory data = abi.encodeCall(IPriceOracle.read, ());
        _checkModes(address(oracle), FailureModes(address(oracle)), data, ORACLE_READ_RETURN_LENGTH, false, GAS_CAP);
    }

    function test_triggerFailureModes() public {
        OracleState memory s = oracle.read();
        bytes memory data = abi.encodeCall(IToxicityTrigger.multiplier, (true, -1e18, 1 << 96, s));
        _checkModes(address(trigger), FailureModes(address(trigger)), data, TRIGGER_RETURN_LENGTH, false, GAS_CAP);
    }

    function test_riskEngineFailureModes() public {
        SwapRecord memory r;
        bytes memory data = abi.encodeCall(IRiskEngine.recordSwap, (r));
        _checkModes(address(risk), FailureModes(address(risk)), data, RISK_RECORD_RETURN_LENGTH, true, RISK_GAS_CAP);
    }

    /// @dev Why the hook checks the length: a call to an address without code SUCCEEDS with empty return data.
    function test_noCodeTargetSucceedsWithEmptyReturn() public {
        (bool ok, uint256 len) = _capped(makeAddr("eoa"), abi.encodeCall(IPriceOracle.read, ()), false);
        assertTrue(ok, "no-code call succeeds");
        assertEq(len, 0, "with no data");
    }

    function test_gasCapLeavesCallerGas() public {
        oracle.setMode(FailureModes.Mode.BurnGas);
        uint256 before = gasleft();
        (bool ok,) = _capped(address(oracle), abi.encodeCall(IPriceOracle.read, ()), false);
        assertFalse(ok);
        assertLt(before - gasleft(), GAS_CAP + 10_000, "caller only lost about the cap");
    }

    function test_triggerDirectionFilter() public {
        OracleState memory s = oracle.read();
        trigger.setMultiplier(2 * WAD);
        trigger.setDirectionFilter(2); // only oneForZero (ETH buys, i.e. after an up-move)
        assertEq(trigger.multiplier(false, -1, 0, s), 2 * WAD);
        assertEq(trigger.multiplier(true, -1, 0, s), WAD);
    }

    // ------------------------------------------------------------------ helpers

    function _checkModes(
        address target,
        FailureModes m,
        bytes memory data,
        uint256 normalLen,
        bool mutating,
        uint256 cap
    ) internal {
        _cap = cap;
        _expect(target, m, FailureModes.Mode.Normal, data, mutating, true, normalLen);
        _expect(target, m, FailureModes.Mode.Revert, data, mutating, false, 0);
        _expect(target, m, FailureModes.Mode.RevertEmpty, data, mutating, false, 0);
        _expect(target, m, FailureModes.Mode.EmptyReturn, data, mutating, true, 0);
        _expect(target, m, FailureModes.Mode.ShortReturn, data, mutating, true, normalLen - 1);
        _expect(target, m, FailureModes.Mode.LongReturn, data, mutating, true, normalLen + 32);
        _expect(target, m, FailureModes.Mode.BurnGas, data, mutating, false, 0);
    }

    function _expect(
        address target,
        FailureModes m,
        FailureModes.Mode mode,
        bytes memory data,
        bool mutating,
        bool expectOk,
        uint256 expectLen
    ) internal {
        m.setMode(mode);
        (bool ok, uint256 len) = _capped(target, data, mutating);
        assertEq(ok, expectOk, "ok");
        if (expectOk) assertEq(len, expectLen, "return length");
    }

    /// @dev Mirrors the hook's pattern: gas cap, and only the return SIZE is inspected (no unbounded copy).
    function _capped(address target, bytes memory data, bool mutating) internal returns (bool ok, uint256 len) {
        uint256 cap = _cap == 0 ? GAS_CAP : _cap;
        if (mutating) {
            assembly ("memory-safe") {
                ok := call(cap, target, 0, add(data, 32), mload(data), 0, 0)
                len := returndatasize()
            }
        } else {
            assembly ("memory-safe") {
                ok := staticcall(cap, target, add(data, 32), mload(data), 0, 0)
                len := returndatasize()
            }
        }
    }
}

/// @notice T0.2: the vault mock implements the ICuratedVault semantics the other lanes rely on.
contract MockVaultFlowTest is Test {
    MockERC20 internal usdc;
    MockStrategyManager internal strategy;
    MockCuratedVault internal vault;
    address internal alice = makeAddr("alice");
    address internal pool = makeAddr("deployedCapital");

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        strategy = new MockStrategyManager(IERC20(address(usdc)));
        vault = new MockCuratedVault(IERC20(address(usdc)), IStrategyManager(address(strategy)));
        strategy.setVault(address(vault));

        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(1_000e6, alice);
        vm.stopPrank();
    }

    function test_depositForwardsToStrategy() public view {
        assertEq(usdc.balanceOf(address(strategy)), 1_000e6);
        assertEq(usdc.balanceOf(address(vault)), 0);
        assertEq(vault.totalAssets(), 1_000e6, "vault NAV == strategy NAV");
    }

    function test_maxWithdrawLimitedByBuffer() public {
        _deploy(900e6); // 900 into the "position", 100 stays as buffer
        assertEq(vault.totalAssets(), 1_000e6, "NAV unchanged by deployment");
        assertEq(vault.maxWithdraw(alice), 100e6, "only the buffer is withdrawable now");

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, alice, 150e6, 100e6));
        vault.withdraw(150e6, alice, alice);
    }

    function test_queueLocksSharesThenProcessesFifo() public {
        _deploy(900e6);
        uint256 shares = vault.convertToShares(500e6);

        vm.prank(alice);
        uint256 id = vault.requestRedeem(shares, alice);
        assertEq(vault.balanceOf(alice), vault.convertToShares(1_000e6) - shares, "shares left the owner");
        assertEq(vault.pendingShares(), shares, "shares locked");
        assertEq(vault.getRequest(id).status, REQUEST_PENDING);

        assertEq(vault.processQueue(10), 0, "buffer short: nothing processed");

        _unwind(900e6); // keeper reduced hedge + position
        assertEq(vault.processQueue(10), 1);
        assertEq(vault.getRequest(id).status, REQUEST_CLAIMABLE);

        vm.prank(alice);
        uint256 assets = vault.claim(id);
        assertEq(assets, 500e6);
        assertEq(usdc.balanceOf(alice), 500e6);
        assertEq(vault.getRequest(id).status, REQUEST_CLAIMED);
        assertEq(vault.totalAssets(), 500e6);
    }

    function test_navGuardBlocksDeposits() public {
        strategy.setNavGuardTripped(true);
        vm.prank(alice);
        vm.expectRevert();
        vault.deposit(1, alice);
    }

    function _deploy(uint256 amount) internal {
        vm.prank(address(strategy));
        usdc.transfer(pool, amount);
        strategy.setOtherNav(int256(amount));
    }

    function _unwind(uint256 amount) internal {
        vm.prank(pool);
        usdc.transfer(address(strategy), amount);
        strategy.setOtherNav(0);
    }
}

/// @notice T0.2: kill-state direction rules (escalate up only, de-escalate down only).
contract MockGuardianTest is Test {
    IGuardian internal guardian;

    function setUp() public {
        guardian = new MockGuardian();
    }

    function test_escalateOnlyUp() public {
        guardian.escalate(KILL_K_REDUCED, "kept<75%");
        guardian.escalate(KILL_DEPOSITS_PAUSED, "pnl30d<0");
        vm.expectRevert(
            abi.encodeWithSelector(IGuardian.Guardian__NotRiskReducing.selector, KILL_DEPOSITS_PAUSED, KILL_K_REDUCED)
        );
        guardian.escalate(KILL_K_REDUCED, "");
    }

    function test_deescalateOnlyDown() public {
        guardian.escalate(KILL_K_REDUCED, "");
        vm.expectRevert(
            abi.encodeWithSelector(IGuardian.Guardian__NotDeescalation.selector, KILL_K_REDUCED, KILL_DEPOSITS_PAUSED)
        );
        guardian.deescalate(KILL_DEPOSITS_PAUSED, "");
        guardian.deescalate(KILL_NORMAL, "recovered");
        assertEq(guardian.killState(), KILL_NORMAL);
    }
}
