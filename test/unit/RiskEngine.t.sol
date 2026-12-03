// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {Test} from "forge-std/Test.sol";

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    FEE_REASON_TRIGGER_FAILED,
    HookConfig,
    Position,
    RISK_FLAG_HEDGE_NEEDED,
    RISK_FLAG_LEFT_RANGE,
    RISK_RECORD_RETURN_LENGTH,
    RiskState,
    RiskUpdate,
    SwapRecord
} from "../../src/interfaces/CuratedTypes.sol";
import {IRiskEngine} from "../../src/interfaces/IRiskEngine.sol";
import {LPMath} from "../../src/libraries/LPMath.sol";
import {MockCuratedHook} from "../mocks/MockCuratedHook.sol";

/// @notice C2 unit tests: bind, access control, every counter and flag path, Δ_book and band, views, parameters.
contract RiskEngineTest is Test {
    int24 internal constant TL = -198_060; // ≈ 2,505 USDC/ETH
    int24 internal constant TU = -194_700; // ≈ 3,505 USDC/ETH
    int24 internal constant T_IN = -196_000; // ≈ 3,078 USDC/ETH
    int24 internal constant T_ABOVE = -190_000; // ≈ 5,600 USDC/ETH (out of range)
    uint128 internal constant LIQ = 1e18; // L_human = 1e6
    uint256 internal constant IDLE = 2e18;

    RiskEngine internal engine;
    uint256 internal constant HOOK_MAX_ORACLE_AGE = 360;

    MockCuratedHook internal hookMock;
    address internal hook;
    address internal strategy = makeAddr("strategy");
    address internal reporter = makeAddr("reporter");
    address internal timelock = makeAddr("timelock");

    function setUp() public {
        engine = new RiskEngine(address(this), 0.5e18, 330);
        hookMock = new MockCuratedHook();
        _setHookMaxOracleAge(HOOK_MAX_ORACLE_AGE);
        hook = address(hookMock);
    }

    function _setHookMaxOracleAge(uint256 maxAge) internal {
        HookConfig memory c;
        (c.baseFee, c.oracleAlertAge, c.maxOracleAge) = (3000, 330, maxAge);
        hookMock.setConfig(c);
    }

    // ------------------------------------------------------------------ helpers

    function _bound() internal {
        engine.bind(hook, strategy, reporter);
    }

    function _withPosition() internal {
        _bound();
        vm.prank(strategy);
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), IDLE);
    }

    function _rec(int24 tick) internal pure returns (SwapRecord memory r) {
        r = SwapRecord({
            zeroForOne: false,
            amount0: 1e18,
            amount1: -3000e6,
            feePips: 3000,
            multiplierWad: 1e18,
            flagged: false,
            oraclePrice: 3078e18,
            oracleAge: 10,
            sqrtPriceX96After: TickMath.getSqrtPriceAtTick(tick),
            tickAfter: tick,
            feeReason: FEE_REASON_BASE
        });
    }

    function _record(SwapRecord memory r) internal returns (RiskUpdate memory) {
        vm.prank(hook);
        return engine.recordSwap(r);
    }

    // ------------------------------------------------------------------ constructor and parameters

    function test_constructor_setsParametersAndAdmin() public {
        vm.expectEmit();
        emit IRiskEngine.HedgeBandSet(0.75e18);
        vm.expectEmit();
        emit RiskEngine.OracleAlertAgeSet(360);
        RiskEngine e = new RiskEngine(timelock, 0.75e18, 360); // 360: inside both [300, 600] and [300, 360]
        assertEq(e.bandEthPer10kWad(), 0.75e18);
        assertEq(e.oracleAlertAge(), 360);
        assertTrue(e.hasRole(e.DEFAULT_ADMIN_ROLE(), timelock));
        assertEq(e.hook(), address(0));
    }

    function test_defaults() public view {
        assertEq(engine.DEFAULT_ORACLE_ALERT_AGE(), 330);
        assertEq(engine.DEFAULT_BAND_ETH_PER_10K(), 0.5e18);
        assertEq(engine.oracleAlertAge(), engine.DEFAULT_ORACLE_ALERT_AGE());
        assertEq(engine.bandEthPer10kWad(), engine.DEFAULT_BAND_ETH_PER_10K());
    }

    function test_heartbeatDelayIsNotAnAlert() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        r.oracleAge = 320; // heartbeat (300 s) plus a normal delay
        _record(r);
        assertEq(engine.riskState().oracleAlertCount, 0);
    }

    function test_constructor_reverts() public {
        vm.expectRevert(RiskEngine.RiskEngine__ZeroAddress.selector);
        new RiskEngine(address(0), 0.5e18, 330);
    }

    /// @dev Boundaries are written against the contract's constants, so a decision on a range only edits the constant.
    function test_hedgeBand_boundaries() public {
        uint256 lo = engine.MIN_BAND_ETH_PER_10K();
        uint256 hi = engine.MAX_BAND_ETH_PER_10K();
        engine.setHedgeBand(lo);
        assertEq(engine.bandEthPer10kWad(), lo);
        engine.setHedgeBand(hi);
        assertEq(engine.bandEthPer10kWad(), hi);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setHedgeBand(lo - 1);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setHedgeBand(hi + 1);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        new RiskEngine(timelock, lo - 1, engine.DEFAULT_ORACLE_ALERT_AGE());
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        new RiskEngine(timelock, hi + 1, engine.DEFAULT_ORACLE_ALERT_AGE());
    }

    /// @dev Owner rule (C2): heartbeat < oracleAlertAge < hook.maxOracleAge. Before bind only > 0 and uint32 apply.
    function test_oracleAlertAge_beforeBind_onlyPositiveAndUint32() public {
        engine.setOracleAlertAge(1);
        engine.setOracleAlertAge(type(uint32).max);
        assertEq(engine.oracleAlertAge(), type(uint32).max);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setOracleAlertAge(0);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setOracleAlertAge(uint256(type(uint32).max) + 1);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        new RiskEngine(timelock, engine.DEFAULT_BAND_ETH_PER_10K(), 0);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        new RiskEngine(timelock, engine.DEFAULT_BAND_ETH_PER_10K(), uint256(type(uint32).max) + 1);
    }

    function test_bind_alertAgeMustBeBelowHookMaxOracleAge() public {
        engine.setOracleAlertAge(HOOK_MAX_ORACLE_AGE); // equal → bind reverts
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.bind(hook, strategy, reporter);
        engine.setOracleAlertAge(HOOK_MAX_ORACLE_AGE - 1); // max − 1 → bind succeeds
        engine.bind(hook, strategy, reporter);
        assertEq(engine.hook(), hook);
    }

    /// @dev The current (constructor) value is checked too: hook max lowered to the engine's 330 → bind reverts.
    function test_bind_revertsWhenCurrentAlertAgeNotBelowHookMax() public {
        _setHookMaxOracleAge(engine.oracleAlertAge());
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.bind(hook, strategy, reporter);
        _setHookMaxOracleAge(engine.oracleAlertAge() - 1);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.bind(hook, strategy, reporter);
    }

    function test_bind_hookWithoutConfigReverts() public {
        vm.expectRevert();
        engine.bind(makeAddr("eoa"), strategy, reporter);
    }

    function test_setOracleAlertAge_afterBind_belowHookMax() public {
        _bound();
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setOracleAlertAge(HOOK_MAX_ORACLE_AGE); // equal → revert
        engine.setOracleAlertAge(HOOK_MAX_ORACLE_AGE - 1); // max − 1 → OK
        assertEq(engine.oracleAlertAge(), HOOK_MAX_ORACLE_AGE - 1);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setOracleAlertAge(HOOK_MAX_ORACLE_AGE + 1);
        // The hook's max is read live: raising it allows a higher alert age.
        _setHookMaxOracleAge(600);
        engine.setOracleAlertAge(599);
        assertEq(engine.oracleAlertAge(), 599);
    }

    function test_setHedgeBand_eventAndRole() public {
        vm.expectEmit(address(engine));
        emit IRiskEngine.HedgeBandSet(0.6e18);
        engine.setHedgeBand(0.6e18);
        bytes32 adminRole = engine.DEFAULT_ADMIN_ROLE();
        vm.prank(hook);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, hook, adminRole)
        );
        engine.setHedgeBand(0.6e18);
    }

    function test_setOracleAlertAge_eventAndRole() public {
        uint256 age = engine.DEFAULT_ORACLE_ALERT_AGE();
        vm.expectEmit(address(engine));
        emit RiskEngine.OracleAlertAgeSet(age);
        engine.setOracleAlertAge(age);
        bytes32 adminRole = engine.DEFAULT_ADMIN_ROLE();
        vm.prank(hook);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, hook, adminRole)
        );
        engine.setOracleAlertAge(age);
    }

    // ------------------------------------------------------------------ bind

    function test_bind_setsAddressesEmitsAndZeroState() public {
        vm.expectEmit(address(engine));
        emit RiskEngine.Bound(hook, strategy, reporter);
        _bound();
        assertEq(engine.hook(), hook);
        assertEq(engine.strategyManager(), strategy);
        assertEq(engine.hedgeReporter(), reporter);
        RiskState memory s = engine.riskState();
        assertEq(s.swapCount, 0, "net of sentinel");
        assertEq(s.flaggedSwapCount, 0);
        assertEq(s.flaggedVolumeUsdc + s.unflaggedVolumeUsdc + s.flaggedFeesUsdc + s.unflaggedFeesUsdc, 0);
        assertEq(s.oracleAlertCount + s.oracleStaleCount + s.failOpenCount, 0);
        assertEq(s.deltaBook, 0);
        assertEq(s.lastUpdate, 0);
        assertEq(engine.hedgeBand(), 0, "no pool price yet");
    }

    function test_bind_twiceReverts() public {
        _bound();
        vm.expectRevert(RiskEngine.RiskEngine__AlreadyBound.selector);
        engine.bind(hook, strategy, reporter);
    }

    function test_bind_zeroAddressReverts() public {
        vm.expectRevert(RiskEngine.RiskEngine__ZeroAddress.selector);
        engine.bind(address(0), strategy, reporter);
        vm.expectRevert(RiskEngine.RiskEngine__ZeroAddress.selector);
        engine.bind(hook, address(0), reporter);
        vm.expectRevert(RiskEngine.RiskEngine__ZeroAddress.selector);
        engine.bind(hook, strategy, address(0));
    }

    function test_bind_nonAdminReverts() public {
        bytes32 adminRole = engine.DEFAULT_ADMIN_ROLE();
        vm.prank(hook);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, hook, adminRole)
        );
        engine.bind(hook, strategy, reporter);
    }

    /// @dev Deploy script order (I2): bind, assert, grant admin to the timelock, renounce. Bind after that reverts.
    function test_bind_afterAdminRenouncedToTimelockReverts() public {
        bytes32 admin = engine.DEFAULT_ADMIN_ROLE();
        engine.grantRole(admin, timelock);
        engine.renounceRole(admin, address(this));
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, address(this), admin)
        );
        engine.bind(hook, strategy, reporter);
    }

    function test_recordSwap_beforeBindReverts() public {
        vm.prank(hook);
        vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotHook.selector, hook));
        engine.recordSwap(_rec(T_IN));
    }

    // ------------------------------------------------------------------ access control

    function test_recordSwap_onlyHook() public {
        _bound();
        vm.prank(strategy);
        vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotHook.selector, strategy));
        engine.recordSwap(_rec(T_IN));
    }

    function test_setPosition_onlyStrategy() public {
        _bound();
        vm.prank(hook);
        vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotStrategyManager.selector, hook));
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), 0);
    }

    function test_setHedgePosition_onlyReporter() public {
        _bound();
        vm.prank(hook);
        vm.expectRevert(abi.encodeWithSelector(IRiskEngine.RiskEngine__NotHedgeReporter.selector, hook));
        engine.setHedgePosition(-1e18);
    }

    // ------------------------------------------------------------------ state pushes

    function test_setPosition_storesAndEmits() public {
        _bound();
        vm.expectEmit(address(engine));
        emit IRiskEngine.PositionSet(TL, TU, LIQ, IDLE);
        vm.prank(strategy);
        engine.setPosition(Position(TL, TU, LIQ, bytes32("salt")), IDLE);
        (int24 tl, int24 tu, uint128 l, uint256 idle) = engine.storedPosition();
        assertEq(tl, TL);
        assertEq(tu, TU);
        assertEq(l, LIQ);
        assertEq(idle, IDLE);
    }

    function test_setPosition_rejectsInvalid() public {
        _bound();
        vm.startPrank(strategy);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setPosition(Position(TU, TL, LIQ, bytes32(0)), 0);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setPosition(Position(TickMath.MIN_TICK - 1, TU, LIQ, bytes32(0)), 0);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setPosition(Position(TL, TickMath.MAX_TICK + 1, LIQ, bytes32(0)), 0);
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), type(uint80).max); // max accepted
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setPosition(Position(TL, TU, LIQ, bytes32(0)), uint256(type(uint80).max) + 1);
        // An empty position (strategy pulled) needs no valid range.
        engine.setPosition(Position(0, 0, 0, bytes32(0)), IDLE);
        vm.stopPrank();
    }

    function test_setHedgePosition_storesEmitsAndBounds() public {
        _bound();
        vm.expectEmit(address(engine));
        emit IRiskEngine.HedgePositionSet(-5e18);
        vm.prank(reporter);
        engine.setHedgePosition(-5e18);
        assertEq(engine.riskState().hedgePosition, -5e18);
        vm.prank(reporter);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setHedgePosition(int256(type(int96).max) + 1);
        vm.prank(reporter);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.setHedgePosition(int256(type(int96).min) - 1);
        vm.prank(reporter);
        engine.setHedgePosition(type(int96).max); // the bounds themselves are accepted
        vm.prank(reporter);
        engine.setHedgePosition(type(int96).min);
    }

    // ------------------------------------------------------------------ recordSwap: wire format

    function test_recordSwap_returnsExactly192Bytes() public {
        _withPosition();
        vm.prank(hook);
        (bool ok, bytes memory ret) = address(engine).call(abi.encodeCall(IRiskEngine.recordSwap, (_rec(T_IN))));
        assertTrue(ok);
        assertEq(ret.length, RISK_RECORD_RETURN_LENGTH);
    }

    // ------------------------------------------------------------------ recordSwap: counters and flows

    function test_recordSwap_unflaggedUsdcIn() public {
        _withPosition();
        vm.warp(1_000);
        _record(_rec(T_IN));
        RiskState memory s = engine.riskState();
        assertEq(s.swapCount, 1);
        assertEq(s.flaggedSwapCount, 0);
        assertEq(s.unflaggedVolumeUsdc, 3000e6);
        assertEq(s.unflaggedFeesUsdc, 9e6, "3000 USDC x 0.30%");
        assertEq(s.flaggedVolumeUsdc + s.flaggedFeesUsdc, 0);
        assertEq(s.lastUpdate, 1_000);
        assertEq(s.oracleAlertCount + s.oracleStaleCount + s.failOpenCount, 0);
    }

    function test_recordSwap_flaggedEthIn_feeAtOraclePrice() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        (r.zeroForOne, r.amount0, r.amount1, r.feePips, r.flagged, r.feeReason) =
        (true, -1e18, 3070e6, 6000, true, FEE_REASON_SURCHARGED);
        _record(r);
        RiskState memory s = engine.riskState();
        assertEq(s.flaggedSwapCount, 1);
        assertEq(s.flaggedVolumeUsdc, 3070e6);
        assertEq(s.flaggedFeesUsdc, 18.468e6, "0.006 ETH x 3078 USDC");
        assertEq(s.unflaggedVolumeUsdc + s.unflaggedFeesUsdc, 0);
    }

    function test_recordSwap_oracleFailed_feeAtPoolPrice_failOpen_noAlert() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        (r.zeroForOne, r.amount0, r.amount1) = (true, -1e18, 3000e6);
        (r.oraclePrice, r.oracleAge, r.feeReason) = (0, type(uint256).max, FEE_REASON_ORACLE_FAILED);
        _record(r);
        RiskState memory s = engine.riskState();
        uint256 poolPrice = LPMath.priceWadFromSqrtPriceX96(r.sqrtPriceX96After);
        assertEq(s.unflaggedFeesUsdc, FullMath.mulDiv(3e15, poolPrice, 1e30));
        assertEq(s.failOpenCount, 1);
        assertEq(s.oracleAlertCount, 0, "a failed read is not an age alert");
        assertEq(s.oracleStaleCount, 0);
    }

    function test_recordSwap_triggerFailed_failOpen() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        r.feeReason = FEE_REASON_TRIGGER_FAILED;
        _record(r);
        assertEq(engine.riskState().failOpenCount, 1);
    }

    function test_recordSwap_staleCountsStaleAndAlert() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        (r.oracleAge, r.feeReason) = (361, FEE_REASON_ORACLE_STALE);
        _record(r);
        RiskState memory s = engine.riskState();
        assertEq(s.oracleStaleCount, 1);
        assertEq(s.oracleAlertCount, 1);
        assertEq(s.failOpenCount, 0);
    }

    function test_recordSwap_alertIsStrictlyAboveAlertAge() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        r.oracleAge = 330;
        _record(r);
        assertEq(engine.riskState().oracleAlertCount, 0, "age == alertAge is not an alert");
        r.oracleAge = 331;
        _record(r);
        assertEq(engine.riskState().oracleAlertCount, 1);
    }

    // ------------------------------------------------------------------ recordSwap: Δ_book, band, flags

    function test_recordSwap_deltaBookAndBand() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        RiskUpdate memory u = _record(r);
        uint256 deltaPos = LPMath.deltaRaw(r.sqrtPriceX96After, TL, TU, LIQ);
        assertEq(u.deltaBook, int256(deltaPos + IDLE), "position delta (up) + idle ETH");
        uint256 capital = LPMath.valueRaw(r.sqrtPriceX96After, TL, TU, LIQ);
        assertEq(u.band, capital * 0.5e18 / 10_000e18, "0.5 ETH per $10K of LP capital");
        assertEq(u.tickLower, TL);
        assertEq(u.tickUpper, TU);
        assertEq(u.hedgePosition, 0);
        assertTrue(u.flags & RISK_FLAG_HEDGE_NEEDED != 0, "unhedged");
        // Views agree with the returned update.
        assertEq(engine.riskState().deltaBook, u.deltaBook);
        assertEq(engine.deltaBookAt(r.sqrtPriceX96After), u.deltaBook);
        assertEq(engine.hedgeBand(), u.band);
    }

    function test_recordSwap_hedgeNeeded_onlyBeyondBand() public {
        _withPosition();
        RiskUpdate memory u = _record(_rec(T_IN));
        int256 d = u.deltaBook;
        int256 band = int256(u.band);

        vm.prank(reporter);
        engine.setHedgePosition(-d); // fully hedged
        assertEq(_record(_rec(T_IN)).flags & RISK_FLAG_HEDGE_NEEDED, 0);

        vm.prank(reporter);
        engine.setHedgePosition(-d + band); // gap == band: not beyond
        assertEq(_record(_rec(T_IN)).flags & RISK_FLAG_HEDGE_NEEDED, 0);

        vm.prank(reporter);
        engine.setHedgePosition(-d + band + 1); // gap > band
        assertTrue(_record(_rec(T_IN)).flags & RISK_FLAG_HEDGE_NEEDED != 0);

        vm.prank(reporter);
        engine.setHedgePosition(-d - band - 1); // over-hedged: gap < −band
        RiskUpdate memory v = _record(_rec(T_IN));
        assertTrue(v.flags & RISK_FLAG_HEDGE_NEEDED != 0);
        assertEq(v.hedgePosition, -d - band - 1);
    }

    function test_recordSwap_leftRange_flagOnlyOnExit() public {
        _withPosition();
        assertEq(_record(_rec(T_ABOVE)).flags & RISK_FLAG_LEFT_RANGE, 0, "first swap: no previous tick");
        assertEq(_record(_rec(T_ABOVE)).flags & RISK_FLAG_LEFT_RANGE, 0, "out -> out");
        assertEq(_record(_rec(T_IN)).flags & RISK_FLAG_LEFT_RANGE, 0, "out -> in");
        assertEq(_record(_rec(T_IN)).flags & RISK_FLAG_LEFT_RANGE, 0, "in -> in");
        assertTrue(_record(_rec(T_ABOVE)).flags & RISK_FLAG_LEFT_RANGE != 0, "in -> out");
        _record(_rec(T_IN));
        assertTrue(_record(_rec(TU)).flags & RISK_FLAG_LEFT_RANGE != 0, "tickUpper is outside [tl, tu)");
        _record(_rec(TL));
        assertEq(_record(_rec(T_IN)).flags & RISK_FLAG_LEFT_RANGE, 0, "tickLower is inside");
    }

    function test_recordSwap_noPosition_idleOnly() public {
        _bound();
        vm.prank(strategy);
        engine.setPosition(Position(0, 0, 0, bytes32(0)), IDLE);
        _record(_rec(T_IN));
        RiskUpdate memory u = _record(_rec(T_ABOVE));
        assertEq(u.deltaBook, int256(IDLE));
        assertEq(u.band, 0);
        assertEq(u.flags & RISK_FLAG_LEFT_RANGE, 0);
        assertTrue(u.flags & RISK_FLAG_HEDGE_NEEDED != 0);
    }

    /// @dev Per-swap volume: up to type(uint64).max − 1 fits on top of the sentinel; max + 1 reverts the bounds check.
    function test_recordSwap_volumeBounds() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        r.feePips = 0;
        r.amount1 = -int128(uint128(type(uint64).max) - 1);
        _record(r);
        assertEq(engine.riskState().unflaggedVolumeUsdc, type(uint64).max - 1);
        r.amount1 = -int128(uint128(type(uint64).max) + 1);
        vm.prank(hook);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.recordSwap(r);
    }

    /// @dev Per-swap fee at max + 1 reverts the bounds check: ETH-in, 100% fee, price 1e12 USDC/ETH ⇒ fee = amount0.
    function test_recordSwap_feeBounds() public {
        _withPosition();
        SwapRecord memory r = _rec(T_IN);
        (r.zeroForOne, r.amount1, r.feePips, r.oraclePrice) = (true, 1e6, 1e6, 1e30);
        r.amount0 = -int128(uint128(type(uint64).max) + 1);
        vm.prank(hook);
        vm.expectRevert(IRiskEngine.RiskEngine__ParameterOutOfBounds.selector);
        engine.recordSwap(r);
        r.amount0 = -int128(uint128(type(uint64).max) - 1); // fits on top of the sentinel
        _record(r);
        assertEq(engine.riskState().unflaggedFeesUsdc, type(uint64).max - 1);
    }
}
