// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {PriceOracle} from "../../src/PriceOracle.sol";
import {LastMove, ORACLE_READ_RETURN_LENGTH, OracleState, PriceUpdate} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {Roles} from "../../src/interfaces/Roles.sol";

import {PriceOracleTestBase} from "./PriceOracleTestBase.sol";

contract PriceOracleTest is PriceOracleTestBase {
    bytes32 internal constant SIGNER = Roles.ORACLE_SIGNER_ROLE;

    function setUp() public {
        _deploy(3, 2);
    }

    // ================================================================== constructor

    function test_constructor_defaults() public view {
        assertEq(oracle.quorum(), 2);
        assertEq(oracle.signerCount(), 3);
        assertEq(oracle.maxChangeBps(), 150);
        assertEq(oracle.maxFutureDrift(), 1);
        assertEq(oracle.maxUpdateAge(), 60);
        assertEq(oracle.recoveryRateBps(), 5);
        assertTrue(oracle.hasRole(oracle.DEFAULT_ADMIN_ROLE(), admin));
        for (uint256 i; i < 3; ++i) {
            assertTrue(oracle.hasRole(SIGNER, addrs[i]));
        }
        assertFalse(oracle.hasRole(SIGNER, addrs[3]));
    }

    function test_constructor_emitsParameters() public {
        address[] memory s = _firstSigners(1);
        vm.expectEmit(false, false, false, true);
        emit IPriceOracle.QuorumSet(1);
        vm.expectEmit(false, false, false, true);
        emit IPriceOracle.MaxChangeBpsSet(150);
        vm.expectEmit(false, false, false, true);
        emit IPriceOracle.MaxFutureDriftSet(1);
        vm.expectEmit(false, false, false, true);
        emit PriceOracle.MaxUpdateAgeSet(60);
        vm.expectEmit(false, false, false, true);
        emit PriceOracle.RecoveryRateBpsSet(5);
        new PriceOracle(admin, s, 1);
    }

    function test_constructor_revertsOnZeroAdmin() public {
        vm.expectRevert(PriceOracle.PriceOracle__ZeroAdmin.selector);
        new PriceOracle(address(0), _firstSigners(1), 1);
    }

    function test_constructor_revertsOnZeroQuorum() public {
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        new PriceOracle(admin, _firstSigners(1), 0);
    }

    function test_constructor_revertsOnQuorumAboveSigners() public {
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        new PriceOracle(admin, _firstSigners(2), 3);
    }

    function test_constructor_revertsOnMinorityQuorum() public {
        // 1-of-2 and 2-of-4 are not majorities.
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        new PriceOracle(admin, _firstSigners(2), 1);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        new PriceOracle(admin, _firstSigners(4), 2);
    }

    function test_constructor_revertsOnHugeQuorum() public {
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        new PriceOracle(admin, _firstSigners(1), uint256(type(uint64).max) + 1);
    }

    function test_constructor_revertsOnZeroSigner() public {
        address[] memory s = new address[](1);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        new PriceOracle(admin, s, 1);
    }

    function test_constructor_duplicateSignerCountsOnce() public {
        address[] memory s = new address[](2);
        s[0] = addrs[0];
        s[1] = addrs[0];
        PriceOracle o = new PriceOracle(admin, s, 1);
        assertEq(o.signerCount(), 1);
    }

    // ================================================================== read / isStale

    function test_read_beforeFirstUpdate_is192ZeroBytes() public view {
        bytes memory ret = _rawRead();
        assertEq(ret.length, ORACLE_READ_RETURN_LENGTH);
        assertEq(keccak256(ret), keccak256(new bytes(192)));
    }

    function test_read_afterUpdate_is192Bytes_withValues() public {
        LastMove memory m = LastMove({timestamp: T0 - 1, direction: -1, sizeBps: 7});
        PriceUpdate memory u = _upd(P0, T0, m);
        _push(u);
        bytes memory ret = _rawRead();
        assertEq(ret.length, ORACLE_READ_RETURN_LENGTH);
        OracleState memory s = abi.decode(ret, (OracleState));
        assertEq(s.price, P0);
        assertEq(s.sqrtPriceX96, u.sqrtPriceX96);
        assertEq(s.timestamp, T0);
        assertEq(s.lastMove.timestamp, T0 - 1);
        assertEq(s.lastMove.direction, -1);
        assertEq(s.lastMove.sizeBps, 7);
    }

    function test_read_atMaxPackedValues_is192Bytes() public {
        // Largest values the narrow types allow (price = uint128 max needs a matching sqrt), first update unbounded.
        uint256 price = type(uint128).max;
        uint256 ts = T0;
        LastMove memory m = LastMove({timestamp: ts, direction: 1, sizeBps: type(uint16).max});
        _push(_upd(price, ts, m));
        bytes memory ret = _rawRead();
        assertEq(ret.length, 192);
        OracleState memory s = abi.decode(ret, (OracleState));
        assertEq(s.price, price);
        assertEq(s.lastMove.sizeBps, type(uint16).max);
        assertEq(s.lastMove.direction, 1);
    }

    function test_isStale_beforeFirstUpdate() public view {
        assertTrue(oracle.isStale(360));
        assertTrue(oracle.isStale(type(uint256).max));
    }

    function test_isStale_boundaries() public {
        _seed();
        assertFalse(oracle.isStale(360));
        vm.warp(T0 + 360);
        assertFalse(oracle.isStale(360), "age == maxAge is fresh");
        vm.warp(T0 + 361);
        assertTrue(oracle.isStale(360), "age == maxAge + 1 is stale");
        assertFalse(oracle.isStale(type(uint256).max));
        assertTrue(oracle.isStale(0));
    }

    function test_isStale_futureTimestampIsFresh() public {
        _push(_upd(P0, T0 + 1)); // allowed by maxFutureDrift
        assertFalse(oracle.isStale(0));
    }

    // ================================================================== update: accepted paths

    function test_update_storesAndEmits() public {
        LastMove memory m = LastMove({timestamp: T0, direction: 1, sizeBps: 6});
        PriceUpdate memory u = _upd(P0, T0, m);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectEmit(address(oracle));
        emit IPriceOracle.PriceUpdated(P0, u.sqrtPriceX96, T0, T0, 1, 6, 2);
        oracle.update(u, sigs);
        assertFalse(oracle.isStale(0));
    }

    function test_update_permissionlessRelay() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 2);
        vm.prank(makeAddr("anyone"));
        oracle.update(u, sigs);
        assertEq(oracle.read().price, P0);
    }

    function test_update_acceptsMoreThanQuorum_reportsSignerCount() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 3);
        vm.expectEmit(address(oracle));
        emit IPriceOracle.PriceUpdated(P0, u.sqrtPriceX96, T0, 0, 0, 0, 3);
        oracle.update(u, sigs);
    }

    function test_update_carriedLastMoveAccepted() public {
        LastMove memory m = LastMove({timestamp: T0, direction: 1, sizeBps: 9});
        _push(_upd(P0, T0, m));
        // Deviation push 20 s later: new price, same lastMove.
        vm.warp(T0 + 20);
        _push(_upd(P0 * 10_012 / 10_000, T0 + 20, m));
        OracleState memory s = oracle.read();
        assertEq(s.price, P0 * 10_012 / 10_000);
        assertEq(s.lastMove.timestamp, T0);
        assertEq(s.lastMove.sizeBps, 9);
    }

    function test_update_newerLastMoveAccepted() public {
        _push(_upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 9})));
        vm.warp(T0 + 3);
        _push(_upd(P0, T0 + 3, LastMove({timestamp: T0 + 3, direction: -1, sizeBps: 12})));
        assertEq(oracle.read().lastMove.direction, -1);
    }

    function test_update_futureWithinDriftAccepted() public {
        _push(_upd(P0, T0 + 1));
        assertEq(oracle.read().timestamp, T0 + 1);
    }

    function test_update_exactlyMaxUpdateAgeAccepted() public {
        vm.warp(T0 + 60);
        _push(_upd(P0, T0));
        assertEq(oracle.read().timestamp, T0);
    }

    // ================================================================== update: rejections (timestamps)

    function test_update_rejectsEqualTimestamp() public {
        _seed();
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__NonMonotonicTimestamp.selector, T0, T0));
        oracle.update(u, sigs);
    }

    function test_update_rejectsOutOfOrder() public {
        vm.warp(T0 + 10);
        _push(_upd(P0, T0 + 10));
        PriceUpdate memory u = _upd(P0, T0 + 5);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(
            abi.encodeWithSelector(IPriceOracle.PriceOracle__NonMonotonicTimestamp.selector, T0 + 10, T0 + 5)
        );
        oracle.update(u, sigs);
    }

    function test_update_rejectsZeroTimestampFirst() public {
        PriceUpdate memory u = _upd(P0, 0);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__NonMonotonicTimestamp.selector, 0, 0));
        oracle.update(u, sigs);
    }

    function test_update_rejectsFuture() public {
        PriceUpdate memory u = _upd(P0, T0 + 2);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__TimestampInFuture.selector, T0 + 2, T0));
        oracle.update(u, sigs);
    }

    function test_update_rejectsTimestampBeyondUint40() public {
        PriceUpdate memory u = _upd(P0, uint256(type(uint40).max) + 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IPriceOracle.PriceOracle__TimestampInFuture.selector, uint256(type(uint40).max) + 1, T0
            )
        );
        oracle.update(u, new bytes[](0));
    }

    function test_update_rejectsTooOld() public {
        vm.warp(T0 + 61);
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(PriceOracle.PriceOracle__UpdateTooOld.selector, T0, 60));
        oracle.update(u, sigs);
    }

    // ================================================================== update: rejections (signatures)

    function test_update_rejectsUnsigned() public {
        PriceUpdate memory u = _upd(P0, T0);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__QuorumNotMet.selector, 0, 2));
        oracle.update(u, new bytes[](0));
    }

    function test_update_rejectsBelowQuorum() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 1);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__QuorumNotMet.selector, 1, 2));
        oracle.update(u, sigs);
    }

    function test_update_rejectsUnauthorizedSigner() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes32 d = oracle.hashUpdate(u);
        // addrs[3] is not registered; pair it with a registered signer in ascending order.
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = _sigOf(keys[0], d);
        sigs[1] = _sigOf(keys[3], d);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__UnauthorizedSigner.selector, addrs[3]));
        oracle.update(u, sigs);
    }

    function test_update_rejectsSignatureOverOtherPayload() public {
        PriceUpdate memory u = _upd(P0, T0);
        PriceUpdate memory other = _upd(P0 + 1e18, T0);
        bytes[] memory sigs = _sign(other, 2);
        vm.expectRevert(); // recovers to an unregistered address
        oracle.update(u, sigs);
    }

    function test_update_rejectsMalformedSignature() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 2);
        sigs[0] = hex"1234";
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__UnauthorizedSigner.selector, address(0)));
        oracle.update(u, sigs);
    }

    function test_update_rejectsHighSSignature() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes32 d = oracle.hashUpdate(u);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[0], d);
        uint256 n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = abi.encodePacked(r, bytes32(n - uint256(s)), v == 27 ? uint8(28) : uint8(27));
        sigs[1] = _sigOf(keys[1], d);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__UnauthorizedSigner.selector, address(0)));
        oracle.update(u, sigs);
    }

    function test_update_rejectsDuplicateSigner() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes32 d = oracle.hashUpdate(u);
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = _sigOf(keys[0], d);
        sigs[1] = _sigOf(keys[0], d);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__DuplicateSigner.selector, addrs[0]));
        oracle.update(u, sigs);
    }

    function test_update_rejectsUnsortedSigners() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes32 d = oracle.hashUpdate(u);
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = _sigOf(keys[1], d);
        sigs[1] = _sigOf(keys[0], d);
        vm.expectRevert(IPriceOracle.PriceOracle__SignersNotSorted.selector);
        oracle.update(u, sigs);
    }

    // ================================================================== update: rejections (values)

    function test_update_rejectsZeroPrice() public {
        PriceUpdate memory u = _upd(P0, T0);
        u.price = 0;
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidPrice.selector);
    }

    function test_update_rejectsPriceAboveUint128() public {
        PriceUpdate memory u = _upd(P0, T0);
        u.price = uint256(type(uint128).max) + 1;
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidPrice.selector);
    }

    function test_update_rejectsZeroSqrtPrice() public {
        PriceUpdate memory u = _upd(P0, T0);
        u.sqrtPriceX96 = 0;
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidPrice.selector);
    }

    function test_update_rejectsSqrtPriceAboveUint160() public {
        PriceUpdate memory u = _upd(P0, T0);
        u.sqrtPriceX96 = uint256(type(uint160).max) + 1;
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidPrice.selector);
    }

    function test_update_rejectsDirectionOutOfRange() public {
        PriceUpdate memory u = _upd(P0, T0, LastMove({timestamp: T0, direction: 2, sizeBps: 6}));
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidLastMove.selector);
        u.lastMove.direction = -2;
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidLastMove.selector);
    }

    function test_update_rejectsMoveTimestampAboveUint40() public {
        PriceUpdate memory u =
            _upd(P0, T0, LastMove({timestamp: uint256(type(uint40).max) + 1, direction: 1, sizeBps: 6}));
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidLastMove.selector);
    }

    function test_update_rejectsSizeAboveUint16() public {
        PriceUpdate memory u =
            _upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: uint256(type(uint16).max) + 1}));
        _expectRangeRevert(u, IPriceOracle.PriceOracle__InvalidLastMove.selector);
    }

    function test_update_rejectsMoveTimestampWithoutDirection() public {
        _expectRangeRevert(
            _upd(P0, T0, LastMove({timestamp: T0, direction: 0, sizeBps: 0})),
            IPriceOracle.PriceOracle__InvalidLastMove.selector
        );
        _expectRangeRevert(
            _upd(P0, T0, LastMove({timestamp: 0, direction: 1, sizeBps: 6})),
            IPriceOracle.PriceOracle__InvalidLastMove.selector
        );
    }

    function test_update_rejectsSizeWithoutDirection() public {
        _expectRangeRevert(
            _upd(P0, T0, LastMove({timestamp: 0, direction: 0, sizeBps: 6})),
            IPriceOracle.PriceOracle__InvalidLastMove.selector
        );
        _expectRangeRevert(
            _upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 0})),
            IPriceOracle.PriceOracle__InvalidLastMove.selector
        );
    }

    function test_update_rejectsMoveAfterUpdate() public {
        PriceUpdate memory u = _upd(P0, T0, LastMove({timestamp: T0 + 1, direction: 1, sizeBps: 6}));
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(IPriceOracle.PriceOracle__InvalidLastMove.selector);
        oracle.update(u, sigs);
    }

    function test_update_rejectsMoveGoingBackInTime() public {
        _push(_upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 6})));
        vm.warp(T0 + 5);
        PriceUpdate memory u = _upd(P0, T0 + 5, LastMove({timestamp: T0 - 1, direction: 1, sizeBps: 6}));
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(IPriceOracle.PriceOracle__InvalidLastMove.selector);
        oracle.update(u, sigs);
    }

    function test_update_rejectsClearingStoredMove() public {
        _push(_upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 6})));
        vm.warp(T0 + 5);
        PriceUpdate memory u = _upd(P0, T0 + 5);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(IPriceOracle.PriceOracle__InvalidLastMove.selector);
        oracle.update(u, sigs);
    }

    function test_update_rejectsRewrittenCarriedMove() public {
        _push(_upd(P0, T0, LastMove({timestamp: T0, direction: 1, sizeBps: 6})));
        vm.warp(T0 + 5);
        // Same move timestamp, different size.
        PriceUpdate memory u = _upd(P0, T0 + 5, LastMove({timestamp: T0, direction: 1, sizeBps: 7}));
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(IPriceOracle.PriceOracle__InvalidLastMove.selector);
        oracle.update(u, sigs);
        // Same move timestamp, different direction.
        u = _upd(P0, T0 + 5, LastMove({timestamp: T0, direction: -1, sizeBps: 6}));
        sigs = _sign(u, 2);
        vm.expectRevert(IPriceOracle.PriceOracle__InvalidLastMove.selector);
        oracle.update(u, sigs);
    }

    function test_update_rejectsMismatchedSqrtPrice() public {
        PriceUpdate memory u = _upd(P0, T0);
        u.sqrtPriceX96 = _sqrtFor(P0 * 10_002 / 10_000); // 2 bp off in price
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(
            abi.encodeWithSelector(IPriceOracle.PriceOracle__SqrtPriceMismatch.selector, P0, u.sqrtPriceX96)
        );
        oracle.update(u, sigs);
    }

    function test_sqrtPriceMatches_toleranceEdges() public view {
        // ~0.9 bp in price accepted, ~1.1 bp rejected (both directions).
        assertTrue(oracle.sqrtPriceMatches(P0, _sqrtFor(P0 * 100_009 / 100_000)));
        assertTrue(oracle.sqrtPriceMatches(P0, _sqrtFor(P0 * 99_991 / 100_000)));
        assertFalse(oracle.sqrtPriceMatches(P0, _sqrtFor(P0 * 100_011 / 100_000)));
        assertFalse(oracle.sqrtPriceMatches(P0, _sqrtFor(P0 * 99_989 / 100_000)));
    }

    function test_sqrtPrice_orientation_3000UsdcPerEth() public pure {
        // price_raw = 3000e6 / 1e18 = 3e-9 → sqrtPriceX96 = sqrt(3e-9) × 2^96 ≈ 4.3395e24.
        uint256 s = _sqrtFor(P0);
        assertApproxEqRel(s, 4_339_505e18, 1e14);
    }

    // ================================================================== change bound and recovery

    function test_bound_withinMaxChangeAccepted() public {
        _seed();
        vm.warp(T0 + 1);
        _push(_upd(P0 * 10_155 / 10_000, T0 + 1)); // 155 bps = 150 + 5 × 1
        assertEq(oracle.read().price, P0 * 10_155 / 10_000);
    }

    function test_bound_justOverRejected() public {
        _seed();
        vm.warp(T0 + 1);
        PriceUpdate memory u = _upd(P0 * 10_156 / 10_000, T0 + 1);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__ChangeTooLarge.selector, 156, 155));
        oracle.update(u, sigs);
    }

    function test_bound_firstUpdateUnbounded() public {
        _push(_upd(1e18, T0));
        assertEq(oracle.read().price, 1e18);
    }

    function test_allowedChangeBps_formula() public view {
        assertEq(oracle.allowedChangeBps(0), 150);
        assertEq(oracle.allowedChangeBps(1), 155);
        assertEq(oracle.allowedChangeBps(300), 1_650);
        assertEq(oracle.allowedChangeBps(570), 3_000);
    }

    /// @notice Acceptance (BACKLOG A1, owner Q2): a real 30% crash is rejected at Δt = 1…569 and admitted at 570.
    function test_recovery_30pctCrash_rejectedUntil569_acceptedAt570() public {
        _seed();
        uint256 crashed = P0 * 7_000 / 10_000; // −30% = 3,000 bps
        uint256[4] memory dts = [uint256(1), 60, 300, 569];
        for (uint256 i; i < dts.length; ++i) {
            uint256 ts = T0 + dts[i];
            vm.warp(ts);
            PriceUpdate memory u = _upd(crashed, ts);
            bytes[] memory sigs = _sign(u, 2);
            vm.expectRevert(
                abi.encodeWithSelector(
                    IPriceOracle.PriceOracle__ChangeTooLarge.selector, 3_000, oracle.allowedChangeBps(dts[i])
                )
            );
            oracle.update(u, sigs);
        }
        vm.warp(T0 + 570);
        _push(_upd(crashed, T0 + 570));
        assertEq(oracle.read().price, crashed);
        assertEq(oracle.read().timestamp, T0 + 570);
    }

    function test_recovery_rejectedUpdatesDoNotAdvanceTheClock() public {
        _seed();
        uint256 crashed = P0 * 7_000 / 10_000;
        // Updaters keep signing the live price every second; every attempt before 570 s fails.
        for (uint256 dt = 1; dt < 570; dt += 37) {
            vm.warp(T0 + dt);
            PriceUpdate memory u = _upd(crashed, T0 + dt);
            bytes[] memory sigs = _sign(u, 2);
            vm.expectRevert();
            oracle.update(u, sigs);
            assertEq(oracle.read().timestamp, T0);
        }
        vm.warp(T0 + 570);
        _push(_upd(crashed, T0 + 570));
    }

    /// @notice Acceptance: a manipulated +30% jump outside the recovery path is rejected.
    function test_recovery_manipulated30pctJumpRejected() public {
        _seed();
        vm.warp(T0 + 12);
        PriceUpdate memory u = _upd(P0 * 13_000 / 10_000, T0 + 12);
        bytes[] memory sigs = _sign(u, 3); // even with every signer
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__ChangeTooLarge.selector, 3_000, 210));
        oracle.update(u, sigs);
    }

    function test_recovery_afterOutage_admittedImmediately() public {
        _seed();
        // Updaters were down for 20 min; the first post-outage update carries the crash.
        vm.warp(T0 + 1_200);
        _push(_upd(P0 * 7_000 / 10_000, T0 + 1_200));
        assertEq(oracle.read().price, P0 * 7_000 / 10_000);
    }

    function test_recovery_followsRateParameter() public {
        _seed();
        vm.prank(admin);
        oracle.setRecoveryRateBps(10);
        uint256 crashed = P0 * 7_000 / 10_000;
        vm.warp(T0 + 284);
        PriceUpdate memory u = _upd(crashed, T0 + 284);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__ChangeTooLarge.selector, 3_000, 2_990));
        oracle.update(u, sigs);
        vm.warp(T0 + 285);
        _push(_upd(crashed, T0 + 285));
    }

    // ================================================================== hashUpdate

    function test_hashUpdate_matchesIndependentDigest() public view {
        PriceUpdate memory u = _upd(P0, T0, LastMove({timestamp: T0 - 2, direction: -1, sizeBps: 8}));
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("CuratedPriceOracle"),
                keccak256("1"),
                block.chainid,
                address(oracle)
            )
        );
        bytes32 moveHash = keccak256(
            abi.encode(
                keccak256("LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)"),
                uint40(T0 - 2),
                int8(-1),
                uint16(8)
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)"
                ),
                uint128(u.price),
                uint160(u.sqrtPriceX96),
                uint40(T0),
                moveHash
            )
        );
        assertEq(oracle.hashUpdate(u), keccak256(abi.encodePacked(hex"1901", domain, structHash)));
    }

    function test_hashUpdate_revertsOutOfRange() public {
        PriceUpdate memory u = _upd(P0, T0);
        u.price = uint256(type(uint128).max) + 1;
        vm.expectRevert(IPriceOracle.PriceOracle__InvalidPrice.selector);
        oracle.hashUpdate(u);
    }

    function test_hashUpdate_bindsChain() public {
        PriceUpdate memory u = _upd(P0, T0);
        bytes32 a = oracle.hashUpdate(u);
        vm.chainId(block.chainid + 1);
        assertTrue(oracle.hashUpdate(u) != a);
    }

    // ================================================================== quorum governance (majority)

    function test_setQuorum_majorityBounds() public {
        vm.startPrank(admin);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setQuorum(1); // 1 of 3 is not a majority
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setQuorum(4); // above M
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setQuorum(0);
        vm.expectEmit(address(oracle));
        emit IPriceOracle.QuorumSet(3);
        oracle.setQuorum(3);
        vm.stopPrank();
        assertEq(oracle.quorum(), 3);
    }

    function test_grantSigner_breakingMajorityReverts() public {
        // 2-of-3 → adding a 4th would make it 2-of-4.
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        vm.prank(admin);
        oracle.grantRole(SIGNER, addrs[3]);
    }

    function test_grantSigner_afterRaisingQuorum() public {
        vm.startPrank(admin);
        oracle.setQuorum(3);
        oracle.grantRole(SIGNER, addrs[3]); // 3-of-4
        vm.stopPrank();
        assertEq(oracle.signerCount(), 4);
    }

    function test_grantSigner_existingIsNoop() public {
        vm.prank(admin);
        oracle.grantRole(SIGNER, addrs[0]);
        assertEq(oracle.signerCount(), 3);
    }

    function test_grantOtherRole_notChecked() public {
        vm.prank(admin);
        oracle.grantRole(keccak256("OTHER"), addrs[5]);
        assertTrue(oracle.hasRole(keccak256("OTHER"), addrs[5]));
    }

    function test_revokeSigner_belowQuorumReverts() public {
        vm.prank(admin);
        oracle.setQuorum(3);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        vm.prank(admin);
        oracle.revokeRole(SIGNER, addrs[0]);
    }

    function test_revokeSigner_keepingMajority() public {
        vm.prank(admin);
        oracle.revokeRole(SIGNER, addrs[2]); // 2-of-2
        assertEq(oracle.signerCount(), 2);
        assertFalse(oracle.hasRole(SIGNER, addrs[2]));
    }

    function test_renounceSigner_belowQuorumReverts() public {
        vm.prank(admin);
        oracle.revokeRole(SIGNER, addrs[2]); // 2-of-2
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        vm.prank(addrs[0]);
        oracle.renounceRole(SIGNER, addrs[0]);
    }

    function test_renounceSigner_keepingMajority() public {
        vm.prank(addrs[1]);
        oracle.renounceRole(SIGNER, addrs[1]);
        assertEq(oracle.signerCount(), 2);
    }

    function test_revokedSignerCannotSign() public {
        vm.prank(admin);
        oracle.revokeRole(SIGNER, addrs[0]);
        PriceUpdate memory u = _upd(P0, T0);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__UnauthorizedSigner.selector, addrs[0]));
        oracle.update(u, sigs);
    }

    // ================================================================== other setters

    function test_setMaxChangeBps_boundsAndEvent() public {
        vm.startPrank(admin);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setMaxChangeBps(9);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setMaxChangeBps(10_001);
        vm.expectEmit(address(oracle));
        emit IPriceOracle.MaxChangeBpsSet(10);
        oracle.setMaxChangeBps(10);
        oracle.setMaxChangeBps(10_000);
        vm.stopPrank();
        assertEq(oracle.maxChangeBps(), 10_000);
    }

    function test_setMaxFutureDrift_boundsAndEvent() public {
        vm.startPrank(admin);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setMaxFutureDrift(6);
        vm.expectEmit(address(oracle));
        emit IPriceOracle.MaxFutureDriftSet(0);
        oracle.setMaxFutureDrift(0);
        vm.stopPrank();
        assertEq(oracle.maxFutureDrift(), 0);
        PriceUpdate memory u = _upd(P0, T0 + 1);
        bytes[] memory sigs = _sign(u, 2);
        vm.expectRevert(abi.encodeWithSelector(IPriceOracle.PriceOracle__TimestampInFuture.selector, T0 + 1, T0));
        oracle.update(u, sigs);
        vm.prank(admin);
        oracle.setMaxFutureDrift(5);
        _push(_upd(P0, T0 + 5));
    }

    function test_setMaxUpdateAge_boundsAndEvent() public {
        vm.startPrank(admin);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setMaxUpdateAge(9);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setMaxUpdateAge(301);
        vm.expectEmit(address(oracle));
        emit PriceOracle.MaxUpdateAgeSet(300);
        oracle.setMaxUpdateAge(300);
        oracle.setMaxUpdateAge(10);
        vm.stopPrank();
        assertEq(oracle.maxUpdateAge(), 10);
    }

    function test_setRecoveryRateBps_boundsAndEvent() public {
        vm.startPrank(admin);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setRecoveryRateBps(0);
        vm.expectRevert(IPriceOracle.PriceOracle__ParameterOutOfBounds.selector);
        oracle.setRecoveryRateBps(101);
        vm.expectEmit(address(oracle));
        emit PriceOracle.RecoveryRateBpsSet(100);
        oracle.setRecoveryRateBps(100);
        oracle.setRecoveryRateBps(1);
        vm.stopPrank();
        assertEq(oracle.recoveryRateBps(), 1);
    }

    function test_setters_onlyAdmin() public {
        address eve = makeAddr("eve");
        bytes32 role = oracle.DEFAULT_ADMIN_ROLE();
        bytes memory err = abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, eve, role);
        vm.startPrank(eve);
        vm.expectRevert(err);
        oracle.setQuorum(3);
        vm.expectRevert(err);
        oracle.setMaxChangeBps(100);
        vm.expectRevert(err);
        oracle.setMaxFutureDrift(2);
        vm.expectRevert(err);
        oracle.setMaxUpdateAge(30);
        vm.expectRevert(err);
        oracle.setRecoveryRateBps(2);
        vm.expectRevert(err);
        oracle.grantRole(SIGNER, eve);
        vm.stopPrank();
    }

    // ================================================================== helpers

    function _firstSigners(uint256 n) internal view returns (address[] memory s) {
        s = new address[](n);
        for (uint256 i; i < n; ++i) {
            s[i] = addrs[i];
        }
    }

    function _rawRead() internal view returns (bytes memory ret) {
        bool ok;
        (ok, ret) = address(oracle).staticcall(abi.encodeCall(IPriceOracle.read, ()));
        assertTrue(ok);
    }

    /// @dev Range failures happen before signatures are checked and before hashing.
    function _expectRangeRevert(PriceUpdate memory u, bytes4 sel) internal {
        vm.expectRevert(sel);
        oracle.update(u, new bytes[](0));
        vm.expectRevert(sel);
        oracle.hashUpdate(u);
    }
}
