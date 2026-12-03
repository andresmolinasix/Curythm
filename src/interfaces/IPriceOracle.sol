// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {OracleState, PriceUpdate} from "./CuratedTypes.sol";

/// @title IPriceOracle — push oracle for the ETH/USDC reference price and the last-move record
/// @notice Fed every second by N-of-M EIP-712 signed updaters (ARCHITECTURE §6). Price = Binance ETHUSDT ÷ smoothed
///         USDCUSDT, USDC per ETH scaled 1e18. A pull design is rejected: arbitrageurs would not post the price that
///         surcharges them.
/// @dev FAIL-OPEN CONTRACT: the hook calls `read()` via a gas-capped `staticcall` and accepts the result only if the
///      return data is exactly `ORACLE_READ_RETURN_LENGTH` (192) bytes. `read()` must therefore never revert in
///      normal operation, must be cheap (a few SLOADs), and must keep the full-width `OracleState` layout.
interface IPriceOracle {
    // ------------------------------------------------------------------ events
    event PriceUpdated(
        uint256 price,
        uint256 sqrtPriceX96,
        uint256 timestamp,
        uint256 lastMoveTimestamp,
        int256 lastMoveDirection,
        uint256 lastMoveSizeBps,
        uint256 signerCount
    );
    event QuorumSet(uint256 quorum);
    event MaxChangeBpsSet(uint256 maxChangeBps);
    event MaxFutureDriftSet(uint256 maxFutureDrift);

    // ------------------------------------------------------------------ errors
    error PriceOracle__NonMonotonicTimestamp(uint256 latest, uint256 attempted);
    error PriceOracle__TimestampInFuture(uint256 timestamp, uint256 blockTimestamp);
    error PriceOracle__QuorumNotMet(uint256 valid, uint256 quorum);
    error PriceOracle__UnauthorizedSigner(address signer);
    error PriceOracle__DuplicateSigner(address signer);
    error PriceOracle__SignersNotSorted();
    error PriceOracle__ChangeTooLarge(uint256 changeBps, uint256 maxChangeBps);
    error PriceOracle__InvalidPrice();
    error PriceOracle__SqrtPriceMismatch(uint256 price, uint256 sqrtPriceX96);
    error PriceOracle__InvalidLastMove();
    error PriceOracle__ParameterOutOfBounds();

    // ------------------------------------------------------------------ reads (hook path)

    /// @notice Latest state. Never reverts; returns zeros before the first update (the hook treats a zero price as
    ///         invalid and fails open).
    function read() external view returns (OracleState memory state);

    /// @notice True if `block.timestamp − state.timestamp > maxAge` or no update has been posted.
    function isStale(uint256 maxAge) external view returns (bool);

    // ------------------------------------------------------------------ updates

    /// @notice Post a signed update. Signatures must come from distinct ORACLE_SIGNER_ROLE holders, sorted by signer
    ///         address ascending, and reach `quorum()`.
    /// @dev Rejects: timestamp ≤ latest (monotonic), timestamp > block.timestamp + maxFutureDrift, zero price,
    ///      `sqrtPriceX96` that disagrees with `price` by more than SQRT_PRICE_TOLERANCE_BPS (pool orientation:
    ///      token0 = ETH 18 dec, token1 = USDC 6 dec, so price_raw = price × 1e6 / 1e36 and
    ///      sqrtPriceX96 = sqrt(price_raw) × 2^96),
    ///      |Δprice| > maxChangeBps vs the latest price, lastMove.direction ∉ {-1, 0, 1}, lastMove newer than the
    ///      update, or a lastMove that goes back in time. Permissionless relay: anyone may submit signed payloads.
    function update(PriceUpdate calldata u, bytes[] calldata signatures) external;

    /// @notice EIP-712 digest that signers sign for `u`.
    function hashUpdate(PriceUpdate calldata u) external view returns (bytes32);

    // ------------------------------------------------------------------ parameters (timelock)
    function quorum() external view returns (uint256);
    function maxChangeBps() external view returns (uint256);
    function maxFutureDrift() external view returns (uint256);
    function setQuorum(uint256 newQuorum) external;
    function setMaxChangeBps(uint256 newMaxChangeBps) external;
    function setMaxFutureDrift(uint256 newMaxFutureDrift) external;
}
