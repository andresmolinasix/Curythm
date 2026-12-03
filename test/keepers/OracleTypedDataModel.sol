// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LastMove, OracleState, PriceUpdate, SQRT_PRICE_TOLERANCE_BPS} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";

/// @title OracleTypedDataModel — TEST-ONLY model of the typed data and packed storage proposed for A1
/// @notice Implements `design/changes/G1-oracle-typed-data.md` so G1 can (1) check that the updater's off-chain
///         EIP-712 digest equals the on-chain `hashUpdate`, and (2) estimate the gas of one push. It is not Lane A's
///         `PriceOracle`: no roles or timelock (signers fixed at construction, setters open), and A1/A3 own the real
///         numbers. The signature/bounds checks follow the `IPriceOracle.update` NatSpec.
/// @dev Storage: slot 0 = price (uint128) | timestamp (uint40) | lastMove.timestamp (uint40) | direction (int8) |
///      sizeBps (uint16) = 232 bits; slot 1 = sqrtPriceX96 (uint160). EIP-712 types are narrow; every atomic value is
///      one 32-byte word, so after the range checks the full-width ABI fields hash identically.
contract OracleTypedDataModel is IPriceOracle, EIP712 {
    bytes32 public constant LAST_MOVE_TYPEHASH = keccak256("LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)");
    bytes32 public constant PRICE_UPDATE_TYPEHASH = keccak256(
        "PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)"
        "LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)"
    );

    struct Packed {
        uint128 price;
        uint40 timestamp;
        uint40 moveTimestamp;
        int8 moveDirection;
        uint16 moveSizeBps;
    }

    Packed internal _s;
    uint160 internal _sqrtPriceX96;

    mapping(address => bool) public isSigner;
    uint256 public quorum;
    uint256 public maxChangeBps;
    uint256 public maxFutureDrift;

    constructor(address[] memory signers, uint256 quorum_, uint256 maxChangeBps_, uint256 maxFutureDrift_)
        EIP712("CuratedPriceOracle", "1")
    {
        for (uint256 i; i < signers.length; ++i) {
            isSigner[signers[i]] = true;
        }
        quorum = quorum_;
        maxChangeBps = maxChangeBps_;
        maxFutureDrift = maxFutureDrift_;
    }

    // ------------------------------------------------------------------ reads

    function read() external view returns (OracleState memory st) {
        Packed memory s = _s;
        st.price = s.price;
        st.sqrtPriceX96 = _sqrtPriceX96;
        st.timestamp = s.timestamp;
        st.lastMove = LastMove({timestamp: s.moveTimestamp, direction: s.moveDirection, sizeBps: s.moveSizeBps});
    }

    function isStale(uint256 maxAge) external view returns (bool) {
        uint256 ts = _s.timestamp;
        return ts == 0 || block.timestamp > ts + maxAge;
    }

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    // ------------------------------------------------------------------ updates

    function hashUpdate(PriceUpdate calldata u) public view returns (bytes32) {
        _checkRanges(u);
        LastMove calldata m = u.lastMove;
        bytes32 moveHash = keccak256(abi.encode(LAST_MOVE_TYPEHASH, m.timestamp, m.direction, m.sizeBps));
        return
            _hashTypedDataV4(
                keccak256(abi.encode(PRICE_UPDATE_TYPEHASH, u.price, u.sqrtPriceX96, u.timestamp, moveHash))
            );
    }

    function update(PriceUpdate calldata u, bytes[] calldata signatures) external {
        Packed memory s = _s;
        if (u.timestamp <= s.timestamp) revert PriceOracle__NonMonotonicTimestamp(s.timestamp, u.timestamp);
        if (u.timestamp > block.timestamp + maxFutureDrift) {
            revert PriceOracle__TimestampInFuture(u.timestamp, block.timestamp);
        }
        LastMove calldata m = u.lastMove;
        if (m.timestamp > u.timestamp || m.timestamp < s.moveTimestamp) revert PriceOracle__InvalidLastMove();
        _checkSqrt(u.price, u.sqrtPriceX96);
        if (s.price != 0) {
            uint256 diff = u.price > s.price ? u.price - s.price : s.price - u.price;
            uint256 changeBps = diff * 10_000 / s.price;
            if (changeBps > maxChangeBps) revert PriceOracle__ChangeTooLarge(changeBps, maxChangeBps);
        }

        bytes32 digest = hashUpdate(u); // also range-checks every field
        uint256 n = signatures.length;
        if (n < quorum) revert PriceOracle__QuorumNotMet(n, quorum);
        address prev;
        for (uint256 i; i < n; ++i) {
            address signer = ECDSA.recover(digest, signatures[i]);
            if (signer == prev) revert PriceOracle__DuplicateSigner(signer);
            if (signer < prev) revert PriceOracle__SignersNotSorted();
            if (!isSigner[signer]) revert PriceOracle__UnauthorizedSigner(signer);
            prev = signer;
        }

        _s = Packed({
            price: uint128(u.price),
            timestamp: uint40(u.timestamp),
            moveTimestamp: uint40(m.timestamp),
            moveDirection: int8(m.direction),
            moveSizeBps: uint16(m.sizeBps)
        });
        _sqrtPriceX96 = uint160(u.sqrtPriceX96);
        emit PriceUpdated(u.price, u.sqrtPriceX96, u.timestamp, m.timestamp, m.direction, m.sizeBps, n);
    }

    // ------------------------------------------------------------------ parameters (open in the model)

    function setQuorum(uint256 v) external {
        quorum = v;
        emit QuorumSet(v);
    }

    function setMaxChangeBps(uint256 v) external {
        maxChangeBps = v;
        emit MaxChangeBpsSet(v);
    }

    function setMaxFutureDrift(uint256 v) external {
        maxFutureDrift = v;
        emit MaxFutureDriftSet(v);
    }

    // ------------------------------------------------------------------ internal

    function _checkRanges(PriceUpdate calldata u) internal pure {
        if (u.price == 0 || u.price > type(uint128).max || u.sqrtPriceX96 == 0 || u.sqrtPriceX96 > type(uint160).max) {
            revert PriceOracle__InvalidPrice();
        }
        if (u.timestamp > type(uint40).max) revert PriceOracle__InvalidPrice();
        LastMove calldata m = u.lastMove;
        if (
            m.timestamp > type(uint40).max || m.direction < -1 || m.direction > 1 || m.sizeBps > type(uint16).max
                || ((m.timestamp == 0) != (m.direction == 0))
        ) revert PriceOracle__InvalidLastMove();
    }

    /// @dev price implied by sqrtPriceX96: (s / 2^96)^2 × 1e30 (raw USDC per wei → USDC per ETH, 1e18).
    function _checkSqrt(uint256 price, uint256 sqrtPriceX96) internal pure {
        uint256 implied = Math.mulDiv(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, 1 << 96), 1e30, 1 << 96);
        uint256 diff = implied > price ? implied - price : price - implied;
        if (diff * 10_000 > price * SQRT_PRICE_TOLERANCE_BPS) {
            revert PriceOracle__SqrtPriceMismatch(price, sqrtPriceX96);
        }
    }
}
