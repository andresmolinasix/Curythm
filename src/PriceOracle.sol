// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControlEnumerable} from "@openzeppelin/contracts/access/extensions/AccessControlEnumerable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LastMove, OracleState, PriceUpdate, SQRT_PRICE_TOLERANCE_BPS} from "./interfaces/CuratedTypes.sol";
import {IPriceOracle} from "./interfaces/IPriceOracle.sol";
import {Roles} from "./interfaces/Roles.sol";

/// @title PriceOracle — N-of-M EIP-712 signed push oracle for ETH/USDC and the last-move record (ARCHITECTURE §6)
/// @notice Updaters push on three events (off-chain rule, G1): a new > 5 bps 1 s move (signal), a > 10 bps price
///         deviation (price and `sqrtPriceX96` change, `lastMove` is carried unchanged) and a 300 s heartbeat. The
///         oracle does not check why an update was pushed; it checks that the update is valid:
///         - **Typed data** (design/changes/G1-oracle-typed-data.md §1): domain `CuratedPriceOracle` / `1`,
///           `PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)`
///           `LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)`. Every value is range-checked before it is
///           hashed, so signers commit to exactly the values the packed storage holds.
///         - **Signatures**: at least `quorum()` 65-byte signatures, every one from an ORACLE_SIGNER_ROLE holder,
///           ordered by signer address strictly ascending (so no signer counts twice).
///         - **Quorum**: a strict majority of the M registered signers, `M/2 < quorum ≤ M`, kept true by every
///           setter, grant, revoke and renounce (owner decision, 2026-12-03).
///         - **Timestamps**: strictly increasing (the replay protection; there is no nonce), at most
///           `maxFutureDrift` (1 s) ahead of `block.timestamp`, and at most `maxUpdateAge` (60 s) behind it.
///         - **lastMove**: `direction ∈ {−1, 0, 1}`; `timestamp == 0 ⇔ direction == 0 ⇔ sizeBps == 0`; not after the
///           update; never earlier than the stored one; a lastMove with the stored timestamp must equal the stored
///           one field for field (a carried lastMove is accepted exactly as stored and cannot be rewritten). No
///           consistency check against consecutive prices (dropped, G1 §2: done off-chain in G1/G4).
///         - **sqrtPriceX96** (pool orientation, token0 = ETH 18 dec, token1 = USDC 6 dec) must imply `price` within
///           `SQRT_PRICE_TOLERANCE_BPS` (1 bp, measured in price space).
///         - **Change bound with a recovery path** (see `allowedChangeBps`).
/// @dev Storage the hook reads is packed in two slots: `_slot0` (price, timestamp, lastMove: 232 bits) and `_slot1`
///      (sqrtPriceX96: 160 bits). Parameters live in a third slot that only `update` reads. `read()` is two SLOADs,
///      never reverts and always returns the full-width 192-byte `OracleState` (zeros before the first update).
///      Parameters are set by DEFAULT_ADMIN_ROLE (the TimelockController) within the bounds below.
contract PriceOracle is IPriceOracle, AccessControlEnumerable, EIP712 {
    // ------------------------------------------------------------------ typed data
    bytes32 public constant LAST_MOVE_TYPEHASH = keccak256("LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)");
    bytes32 public constant PRICE_UPDATE_TYPEHASH = keccak256(
        "PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)"
        "LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)"
    );

    // ------------------------------------------------------------------ defaults (ARCHITECTURE §6, §12)
    uint256 public constant DEFAULT_MAX_CHANGE_BPS = 150;
    uint256 public constant DEFAULT_MAX_FUTURE_DRIFT = 1;
    uint256 public constant DEFAULT_MAX_UPDATE_AGE = 60;
    uint256 public constant DEFAULT_RECOVERY_RATE_BPS = 5;

    // ------------------------------------------------------------------ bounds
    uint256 public constant MIN_MAX_CHANGE_BPS = 10;
    uint256 public constant MAX_MAX_CHANGE_BPS = 10_000;
    uint256 public constant MAX_MAX_FUTURE_DRIFT = 5;
    uint256 public constant MIN_MAX_UPDATE_AGE = 10;
    uint256 public constant MAX_MAX_UPDATE_AGE = 300;
    uint256 public constant MIN_RECOVERY_RATE_BPS = 1;
    uint256 public constant MAX_RECOVERY_RATE_BPS = 100;

    uint256 internal constant BPS = 10_000;
    /// @dev price (USDC per ETH, 1e18) = sqrtPriceX96² / 2^192 × 1e36 / 1e6.
    uint256 internal constant PRICE_SCALE = 1e30;
    uint256 internal constant Q96 = 1 << 96;

    // ------------------------------------------------------------------ implementation-level events and errors
    event MaxUpdateAgeSet(uint256 maxUpdateAge);
    event RecoveryRateBpsSet(uint256 recoveryRateBps);

    /// @notice The update's timestamp is more than `maxAge` seconds behind `block.timestamp`.
    error PriceOracle__UpdateTooOld(uint256 timestamp, uint256 maxAge);
    error PriceOracle__ZeroAdmin();

    // ------------------------------------------------------------------ storage
    /// @dev Slot 0: everything except sqrtPriceX96 (128 + 40 + 40 + 8 + 16 = 232 bits).
    struct Slot0 {
        uint128 price;
        uint40 timestamp;
        uint40 moveTimestamp;
        int8 moveDirection;
        uint16 moveSizeBps;
    }

    /// @dev Parameters (one slot, read by `update` only).
    struct Params {
        uint64 quorum;
        uint32 maxChangeBps;
        uint32 maxFutureDrift;
        uint32 maxUpdateAge;
        uint32 recoveryRateBps;
    }

    Slot0 private _slot0;
    uint160 private _sqrtPriceX96;
    Params private _params;

    /// @param admin Receives DEFAULT_ADMIN_ROLE (the TimelockController in production).
    /// @param signers The initial ORACLE_SIGNER_ROLE holders (M = number of distinct addresses).
    /// @param quorum_ Signatures required per update; must satisfy `M/2 < quorum_ ≤ M`.
    /// @dev maxChangeBps = 150, maxFutureDrift = 1 s, maxUpdateAge = 60 s, recoveryRateBps = 5 bps/s.
    constructor(address admin, address[] memory signers, uint256 quorum_) EIP712("CuratedPriceOracle", "1") {
        if (admin == address(0)) revert PriceOracle__ZeroAdmin();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        if (quorum_ == 0 || quorum_ > type(uint64).max) revert PriceOracle__ParameterOutOfBounds();
        // Quorum first: each grant then checks the majority rule (2·quorum > M).
        _params = Params({
            quorum: uint64(quorum_),
            maxChangeBps: uint32(DEFAULT_MAX_CHANGE_BPS),
            maxFutureDrift: uint32(DEFAULT_MAX_FUTURE_DRIFT),
            maxUpdateAge: uint32(DEFAULT_MAX_UPDATE_AGE),
            recoveryRateBps: uint32(DEFAULT_RECOVERY_RATE_BPS)
        });
        for (uint256 i; i < signers.length; ++i) {
            if (signers[i] == address(0)) revert PriceOracle__ParameterOutOfBounds();
            _grantRole(Roles.ORACLE_SIGNER_ROLE, signers[i]);
        }
        if (quorum_ > getRoleMemberCount(Roles.ORACLE_SIGNER_ROLE)) revert PriceOracle__ParameterOutOfBounds();
        emit QuorumSet(quorum_);
        emit MaxChangeBpsSet(DEFAULT_MAX_CHANGE_BPS);
        emit MaxFutureDriftSet(DEFAULT_MAX_FUTURE_DRIFT);
        emit MaxUpdateAgeSet(DEFAULT_MAX_UPDATE_AGE);
        emit RecoveryRateBpsSet(DEFAULT_RECOVERY_RATE_BPS);
    }

    // ------------------------------------------------------------------ reads (hook path)

    /// @inheritdoc IPriceOracle
    /// @dev Two SLOADs, no checks, no external calls: cannot revert. Zeros before the first update.
    function read() external view returns (OracleState memory state) {
        Slot0 memory s = _slot0;
        state.price = s.price;
        state.sqrtPriceX96 = _sqrtPriceX96;
        state.timestamp = s.timestamp;
        state.lastMove.timestamp = s.moveTimestamp;
        state.lastMove.direction = s.moveDirection;
        state.lastMove.sizeBps = s.moveSizeBps;
    }

    /// @inheritdoc IPriceOracle
    /// @dev A timestamp up to `maxFutureDrift` ahead of `block.timestamp` counts as age 0. Never reverts, including
    ///      for `maxAge = type(uint256).max`.
    function isStale(uint256 maxAge) external view returns (bool) {
        uint256 ts = _slot0.timestamp;
        return ts == 0 || (block.timestamp > ts && block.timestamp - ts > maxAge);
    }

    // ------------------------------------------------------------------ updates

    /// @inheritdoc IPriceOracle
    /// @dev Check order: value ranges (`InvalidPrice` / `TimestampInFuture` / `InvalidLastMove`) → timestamp
    ///      monotonic → not in the future → not too old (`UpdateTooOld`) → lastMove against the stored one →
    ///      sqrtPriceX96 vs price → change bound (first update unbounded) → signatures. Anyone may relay.
    function update(PriceUpdate calldata u, bytes[] calldata signatures) external {
        _checkRanges(u);
        Slot0 memory prev = _slot0;
        Params memory p = _params;

        // Timestamps.
        if (u.timestamp <= prev.timestamp) revert PriceOracle__NonMonotonicTimestamp(prev.timestamp, u.timestamp);
        if (u.timestamp > block.timestamp + p.maxFutureDrift) {
            revert PriceOracle__TimestampInFuture(u.timestamp, block.timestamp);
        }
        if (u.timestamp + p.maxUpdateAge < block.timestamp) {
            revert PriceOracle__UpdateTooOld(u.timestamp, p.maxUpdateAge);
        }

        // lastMove against the update and the stored record.
        LastMove calldata m = u.lastMove;
        if (m.timestamp > u.timestamp || m.timestamp < prev.moveTimestamp) revert PriceOracle__InvalidLastMove();
        if (
            m.timestamp == prev.moveTimestamp
                && (m.direction != int256(prev.moveDirection) || m.sizeBps != prev.moveSizeBps)
        ) revert PriceOracle__InvalidLastMove();

        // sqrtPriceX96 vs price.
        if (!sqrtPriceMatches(u.price, u.sqrtPriceX96)) revert PriceOracle__SqrtPriceMismatch(u.price, u.sqrtPriceX96);

        // Change bound with time-scaled recovery.
        if (prev.price != 0) {
            uint256 changeBps = _changeBps(prev.price, u.price);
            uint256 allowed = _allowed(p, u.timestamp - prev.timestamp);
            if (changeBps > allowed) revert PriceOracle__ChangeTooLarge(changeBps, allowed);
        }

        // Signatures.
        _verifySignatures(_digest(u), signatures, p.quorum);

        _slot0 = Slot0({
            price: uint128(u.price),
            timestamp: uint40(u.timestamp),
            moveTimestamp: uint40(m.timestamp),
            moveDirection: int8(m.direction),
            moveSizeBps: uint16(m.sizeBps)
        });
        _sqrtPriceX96 = uint160(u.sqrtPriceX96);

        emit PriceUpdated(u.price, u.sqrtPriceX96, u.timestamp, m.timestamp, m.direction, m.sizeBps, signatures.length);
    }

    /// @inheritdoc IPriceOracle
    /// @dev Reverts (`InvalidPrice` / `TimestampInFuture` / `InvalidLastMove`) for values that don't fit the narrow
    ///      EIP-712 types or break the stateless lastMove rules, so no signer can be asked to sign them.
    function hashUpdate(PriceUpdate calldata u) external view returns (bytes32) {
        _checkRanges(u);
        return _digest(u);
    }

    /// @notice The largest |Δprice| in bps (vs the stored price, rounded up) that an update `dt` seconds after the
    ///         stored one may carry: `maxChangeBps + recoveryRateBps × dt`.
    /// @dev RECOVERY PATH (owner decision, 2026-12-03). A transient bad print (a wick, an updater bug every signer
    ///      shares) is rejected; a persistent move is admitted once enough time has passed, because rejected updates
    ///      don't advance the stored timestamp and the allowance keeps growing while the updaters keep signing the
    ///      live price. No extra signatures and no governance action are needed. Worst-case time to admit a move of
    ///      X bps: `ceil((X − maxChangeBps) / recoveryRateBps)` seconds after the last accepted update; at the
    ///      defaults (150, 5 bps/s): 30% (3,000 bps) at Δt = 570 s (9.5 min), 99% at 1,950 s. Meanwhile the price
    ///      ages past `maxOracleAge` (360 s), so the hook fails open to the base fee and NAV blocks deposits and
    ///      withdrawals. `maxUpdateAge` limits a back-dated walk by a compromised quorum to the timestamps in
    ///      `[block.timestamp − maxUpdateAge, block.timestamp + maxFutureDrift]`.
    function allowedChangeBps(uint256 dt) external view returns (uint256) {
        return _allowed(_params, dt);
    }

    /// @notice True if `sqrtPriceX96` implies `price` within SQRT_PRICE_TOLERANCE_BPS (1 bp of price).
    /// @dev implied = sqrtPriceX96² / 2^192 × 1e30 (USDC per ETH, 1e18), computed in two full-precision steps.
    function sqrtPriceMatches(uint256 price, uint256 sqrtPriceX96) public pure returns (bool) {
        uint256 implied = Math.mulDiv(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q96), PRICE_SCALE, Q96);
        uint256 diff = implied > price ? implied - price : price - implied;
        return diff * BPS <= price * SQRT_PRICE_TOLERANCE_BPS;
    }

    // ------------------------------------------------------------------ parameters (timelock)

    /// @inheritdoc IPriceOracle
    function quorum() external view returns (uint256) {
        return _params.quorum;
    }

    /// @inheritdoc IPriceOracle
    function maxChangeBps() external view returns (uint256) {
        return _params.maxChangeBps;
    }

    /// @inheritdoc IPriceOracle
    function maxFutureDrift() external view returns (uint256) {
        return _params.maxFutureDrift;
    }

    /// @notice Updates older than this many seconds behind `block.timestamp` are rejected.
    function maxUpdateAge() external view returns (uint256) {
        return _params.maxUpdateAge;
    }

    /// @notice Bps of extra change allowance per second since the last accepted update.
    function recoveryRateBps() external view returns (uint256) {
        return _params.recoveryRateBps;
    }

    /// @notice Number of registered signers (M).
    function signerCount() public view returns (uint256) {
        return getRoleMemberCount(Roles.ORACLE_SIGNER_ROLE);
    }

    /// @inheritdoc IPriceOracle
    /// @dev Requires `M/2 < newQuorum ≤ M`.
    function setQuorum(uint256 newQuorum) external onlyRole(DEFAULT_ADMIN_ROLE) {
        uint256 n = signerCount();
        if (newQuorum > n || 2 * newQuorum <= n) revert PriceOracle__ParameterOutOfBounds();
        _params.quorum = uint64(newQuorum);
        emit QuorumSet(newQuorum);
    }

    /// @inheritdoc IPriceOracle
    /// @dev Bounds [10, 10_000] bps.
    function setMaxChangeBps(uint256 newMaxChangeBps) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (newMaxChangeBps < MIN_MAX_CHANGE_BPS || newMaxChangeBps > MAX_MAX_CHANGE_BPS) {
            revert PriceOracle__ParameterOutOfBounds();
        }
        _params.maxChangeBps = uint32(newMaxChangeBps);
        emit MaxChangeBpsSet(newMaxChangeBps);
    }

    /// @inheritdoc IPriceOracle
    /// @dev Bounds [0, 5] s.
    function setMaxFutureDrift(uint256 newMaxFutureDrift) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (newMaxFutureDrift > MAX_MAX_FUTURE_DRIFT) revert PriceOracle__ParameterOutOfBounds();
        _params.maxFutureDrift = uint32(newMaxFutureDrift);
        emit MaxFutureDriftSet(newMaxFutureDrift);
    }

    /// @notice Set the maximum age of an update at submission. Bounds [10, 300] s.
    function setMaxUpdateAge(uint256 newMaxUpdateAge) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (newMaxUpdateAge < MIN_MAX_UPDATE_AGE || newMaxUpdateAge > MAX_MAX_UPDATE_AGE) {
            revert PriceOracle__ParameterOutOfBounds();
        }
        _params.maxUpdateAge = uint32(newMaxUpdateAge);
        emit MaxUpdateAgeSet(newMaxUpdateAge);
    }

    /// @notice Set the recovery rate of the change bound. Bounds [1, 100] bps/s.
    function setRecoveryRateBps(uint256 newRecoveryRateBps) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (newRecoveryRateBps < MIN_RECOVERY_RATE_BPS || newRecoveryRateBps > MAX_RECOVERY_RATE_BPS) {
            revert PriceOracle__ParameterOutOfBounds();
        }
        _params.recoveryRateBps = uint32(newRecoveryRateBps);
        emit RecoveryRateBpsSet(newRecoveryRateBps);
    }

    // ------------------------------------------------------------------ role hooks (majority quorum)

    /// @dev Adding a signer must keep `2·quorum > M`; raise the quorum first.
    function _grantRole(bytes32 role, address account) internal override returns (bool granted) {
        granted = super._grantRole(role, account);
        if (granted && role == Roles.ORACLE_SIGNER_ROLE && 2 * uint256(_params.quorum) <= signerCount()) {
            revert PriceOracle__ParameterOutOfBounds();
        }
    }

    /// @dev Removing a signer (revoke or renounce) must keep `quorum ≤ M`; lower the quorum first.
    function _revokeRole(bytes32 role, address account) internal override returns (bool revoked) {
        revoked = super._revokeRole(role, account);
        if (revoked && role == Roles.ORACLE_SIGNER_ROLE && _params.quorum > signerCount()) {
            revert PriceOracle__ParameterOutOfBounds();
        }
    }

    // ------------------------------------------------------------------ internals

    /// @dev Ranges of the narrow EIP-712 types plus the stateless lastMove rules.
    function _checkRanges(PriceUpdate calldata u) internal view {
        if (u.price == 0 || u.price > type(uint128).max) revert PriceOracle__InvalidPrice();
        if (u.sqrtPriceX96 == 0 || u.sqrtPriceX96 > type(uint160).max) revert PriceOracle__InvalidPrice();
        if (u.timestamp > type(uint40).max) revert PriceOracle__TimestampInFuture(u.timestamp, block.timestamp);
        LastMove calldata m = u.lastMove;
        if (m.direction < -1 || m.direction > 1) revert PriceOracle__InvalidLastMove();
        if (m.timestamp > type(uint40).max || m.sizeBps > type(uint16).max) revert PriceOracle__InvalidLastMove();
        if ((m.timestamp == 0) != (m.direction == 0) || (m.sizeBps == 0) != (m.direction == 0)) {
            revert PriceOracle__InvalidLastMove();
        }
    }

    function _digest(PriceUpdate calldata u) internal view returns (bytes32) {
        LastMove calldata m = u.lastMove;
        bytes32 moveHash = keccak256(abi.encode(LAST_MOVE_TYPEHASH, m.timestamp, m.direction, m.sizeBps));
        return
            _hashTypedDataV4(
                keccak256(abi.encode(PRICE_UPDATE_TYPEHASH, u.price, u.sqrtPriceX96, u.timestamp, moveHash))
            );
    }

    function _verifySignatures(bytes32 digest, bytes[] calldata signatures, uint256 q) internal view {
        uint256 n = signatures.length;
        if (n < q) revert PriceOracle__QuorumNotMet(n, q);
        address last = address(0);
        for (uint256 i; i < n; ++i) {
            (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecoverCalldata(digest, signatures[i]);
            if (err != ECDSA.RecoverError.NoError || !hasRole(Roles.ORACLE_SIGNER_ROLE, signer)) {
                revert PriceOracle__UnauthorizedSigner(signer);
            }
            if (signer == last) revert PriceOracle__DuplicateSigner(signer);
            if (signer < last) revert PriceOracle__SignersNotSorted();
            last = signer;
        }
    }

    /// @dev |next − prev| × 1e4 / prev, rounded up (prev > 0).
    function _changeBps(uint256 prev, uint256 next) internal pure returns (uint256) {
        uint256 diff = next > prev ? next - prev : prev - next;
        return Math.ceilDiv(diff * BPS, prev);
    }

    function _allowed(Params memory p, uint256 dt) internal pure returns (uint256) {
        return uint256(p.maxChangeBps) + uint256(p.recoveryRateBps) * dt;
    }
}
