// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title Curated Liquidity Hook — shared types, units and wire-format constants (v1)
/// @notice Units used across every interface:
///         - price:       USDC per ETH, scaled 1e18 (3,000 USDC/ETH = 3_000e18)
///         - multiplier:  WAD, 1e18 = 1.0x
///         - fee:         pips, 1e6 = 100% (v4 convention; base fee 3000 = 0.30%)
///         - bps:         1e4 = 100%
///         - ETH amounts: 1e18 (wei); USDC amounts: 1e6
///         - time:        seconds (whole-second `block.timestamp`, ARCHITECTURE §6)
///         - direction:   +1 up-move, -1 down-move, 0 none
///         - sqrtPriceX96: v4 pool orientation (token0 = native ETH, token1 = USDC, raw units), Q64.96
/// @dev FAIL-OPEN WIRE FORMAT (ARCHITECTURE §5). The hook reads the oracle and the trigger with a gas-capped
///      low-level `staticcall` and accepts the return data only if its length is exactly
///      `ORACLE_READ_RETURN_LENGTH` / `TRIGGER_RETURN_LENGTH`. Every field on these paths is `uint256` or `int256`
///      (never bool, enum or a narrower int): `abi.decode` reverts on out-of-range values for narrow types, so
///      full-width fields guarantee that ANY payload of the right length decodes without reverting. Semantic
///      validation (staleness, ranges, direction ∈ {-1, 0, 1}) happens after decoding and fails open to the base
///      fee. Changing a field type or count changes the length constants and requires a design note.
///      RETURNBOMB: the caller must not copy unbounded return data (`(ok, data) = target.staticcall(...)` copies all of
///      it and a hostile callee can return megabytes). Every hook call-out goes through `src/libraries/SafeCall.sol`
///      (excessively-safe-call pattern): assembly call with no output buffer, `returndatasize() == expected` check, then
///      `returndatacopy` of exactly the expected bytes. SafeCall also reverts when the caller cannot forward the full
///      gas cap (EIP-150 63/64), so a swapper cannot starve the oracle/trigger call to escape the surcharge.

/// @notice The latest > moveBps one-second move recorded by the oracle updaters (ARCHITECTURE §6).
struct LastMove {
    uint256 timestamp; // when the move ended (seconds)
    int256 direction; // +1 up, -1 down, 0 none recorded
    uint256 sizeBps; // absolute size of the 1 s move
}

/// @notice What `IPriceOracle.read()` returns. Static tuple: 6 words = 192 bytes ABI-encoded.
struct OracleState {
    uint256 price; // USDC per ETH, 1e18 (Binance ETHUSDT ÷ smoothed USDCUSDT)
    uint256 sqrtPriceX96; // the same price in pool orientation; the oracle checks it against `price` on update
    uint256 timestamp; // observation time (seconds), compared with block.timestamp
    LastMove lastMove;
}

/// @notice An N-of-M signed oracle update (EIP-712 payload).
struct PriceUpdate {
    uint256 price;
    uint256 sqrtPriceX96;
    uint256 timestamp;
    LastMove lastMove;
}

/// @notice The strategy's single active range (ARCHITECTURE §7: single active range in v1).
struct Position {
    int24 tickLower;
    int24 tickUpper;
    uint128 liquidity;
    bytes32 salt;
}

/// @notice Hedge rebalance request (ARCHITECTURE §4 afterSwap, §7 hedge coupling, §10).
struct HedgeIntent {
    int256 deltaBook; // ETH, 1e18: position Δ + idle ETH held by the strategy
    int256 hedgePosition; // ETH, 1e18: current perp position (negative = short)
    int256 gap; // deltaBook + hedgePosition (the uncovered Δ)
    uint256 band; // ETH, 1e18: |gap| above this triggers the intent
    uint256 timestamp;
}

/// @notice Cumulative per-swap accumulators kept on-chain (ARCHITECTURE §2 RiskEngine, §4 afterSwap).
/// @dev Cumulative only: the off-chain monitor (G4) diffs them between blocks. No volatility math on-chain.
struct RiskState {
    uint256 swapCount;
    uint256 flaggedSwapCount;
    uint256 flaggedVolumeUsdc; // 1e6
    uint256 unflaggedVolumeUsdc; // 1e6
    uint256 flaggedFeesUsdc; // 1e6, LP fee charged (oracle-priced if paid in ETH)
    uint256 unflaggedFeesUsdc; // 1e6
    uint256 oracleAlertCount; // swaps priced with oracle age > alert age (1 s)
    uint256 oracleStaleCount; // swaps priced with oracle age > hard max (2 s) → base fee
    uint256 failOpenCount; // swaps where oracle/trigger/risk call failed
    int256 deltaBook; // latest Δ_book (ETH, 1e18)
    int256 hedgePosition; // latest reported perp position (ETH, 1e18)
    uint256 lastUpdate; // timestamp of the last recorded swap
}

/// @notice Inputs the hook passes to the RiskEngine after every swap.
struct SwapRecord {
    bool zeroForOne;
    int128 amount0; // pool BalanceDelta from the swapper's perspective
    int128 amount1;
    uint24 feePips; // LP fee applied
    uint256 multiplierWad; // 1e18 if not surcharged
    bool flagged; // multiplier > 1x was applied
    uint256 oraclePrice; // 0 if the oracle read failed
    uint256 oracleAge; // seconds; type(uint256).max if the read failed
    uint160 sqrtPriceX96After;
    int24 tickAfter;
    uint8 feeReason; // FeeReason constants below
}

/// @notice What `IRiskEngine.recordSwap` returns. Static tuple: 6 words = 192 bytes (fail-open checked).
struct RiskUpdate {
    int256 deltaBook;
    int256 hedgePosition;
    uint256 band;
    int256 tickLower; // active range, for the OutOfRange event
    int256 tickUpper;
    uint256 flags; // RISK_FLAG_* bits below
}

/// @notice A hedge-venue report from the hedge keeper (ARCHITECTURE §10: signed, bounded).
/// @dev Hedge margin is vault capital held on the venue (no separate on-chain Reserve in v1). The cumulative transfer
///      counters let the strategy value USDC in transit between itself and the venue.
struct HedgeReport {
    int256 position; // ETH, 1e18 (negative = short)
    int256 equityUsdc; // 1e6: margin balance + unrealized P&L (what enters NAV)
    uint256 marginBalanceUsdc; // 1e6: collateral on the venue, excluding unrealized P&L
    uint256 fundingPaidUsdc; // 1e6, cumulative
    uint256 cumulativeDepositsUsdc; // 1e6: USDC credited on the venue since inception
    uint256 cumulativeWithdrawalsUsdc; // 1e6: USDC debited on the venue since inception
    uint256 timestamp;
    uint256 nonce; // strictly increasing
}

/// @notice NAV breakdown, all in USDC (1e6), valued at the ORACLE price (ARCHITECTURE §9).
struct NavBreakdown {
    uint256 positionValue;
    uint256 idleUsdc; // includes the withdrawal buffer
    uint256 idleEthValue;
    int256 hedgeEquity;
    uint256 marginInTransit; // USDC sent to / withdrawn from the venue but not yet credited on the other side
    uint256 accruedCosts;
    uint256 total; // positionValue + idleUsdc + idleEthValue + hedgeEquity + marginInTransit − accruedCosts (floor 0)
}

/// @notice Range policy parameters (ARCHITECTURE §7, §12).
struct RangeConfig {
    uint256 widthBelowBps; // ≈ 460 (−4.6%)
    uint256 widthAboveBps; // ≈ 430 (+4.3%)
    uint256 edgeBufferBps; // TBD (backtest)
    uint256 edgeDwell; // T_edge, seconds
    uint8 method; // RECENTRE_METHOD_A / _B
    uint256 maxSlippageBps; // external swap bound
    uint256 maxPoolOracleDeviationBps; // NAV / deposit / withdrawal guard
}

/// @notice Keeper-supplied parameters for a re-centre or capital deployment.
struct RecentreParams {
    uint256 minAmountOut; // external swap min-out (slippage bound)
    bytes swapData; // opaque route data for the ISwapAdapter
    uint256 deadline;
}

/// @notice A queued redemption (ARCHITECTURE §9 withdrawal queue).
struct RedeemRequest {
    address owner;
    address receiver;
    uint256 shares;
    uint256 assets; // set when processed
    uint256 requestedAt; // block.timestamp of requestRedeem
    uint256 processedAt; // block.timestamp of processQueue (0 while pending)
    uint8 status; // REQUEST_* constants below
}

/// @notice Independent emergency switches held by the Guardian (ARCHITECTURE §11, Route v1 §5). Each flag has its own
///         trigger; none implies another except `exitMode`, which also pauses deposits and keeps liquidity pulled.
struct GuardianState {
    uint8 surchargeMode; // SURCHARGE_MODE_*
    bool fallbackActive;
    bool depositsPaused;
    bool exitMode;
}

/// @notice Hook parameters (ARCHITECTURE §5, §12). Bounds are enforced by the implementation's setters.
struct HookConfig {
    uint24 baseFee; // 3000
    uint24 minFee;
    uint24 maxFee; // ≤ LPFeeLibrary.MAX_LP_FEE
    uint256 maxMultiplierWad; // k cap: ≤ 2e18 (k > 2 needs a proposal); guardian may only lower it
    uint256 oracleAlertAge; // 1 s
    uint256 maxOracleAge; // 2 s hard: older → base fee
    uint256 oracleGas; // staticcall gas cap
    uint256 triggerGas; // staticcall gas cap
    uint256 riskGas; // call gas cap for RiskEngine.recordSwap
    uint256 maxPoolOracleDeviationBps; // Alert threshold
}

// ---------------------------------------------------------------------------------------------------------------
// Wire-format lengths (fail-open checks, ARCHITECTURE §5)
// ---------------------------------------------------------------------------------------------------------------

uint256 constant ORACLE_READ_RETURN_LENGTH = 6 * 32; // abi.encode(OracleState)
uint256 constant TRIGGER_RETURN_LENGTH = 32; // abi.encode(uint256 multiplierWad)
uint256 constant RISK_RECORD_RETURN_LENGTH = 6 * 32; // abi.encode(RiskUpdate)

uint256 constant WAD = 1e18;

// Max disagreement between `price` and `sqrtPriceX96` accepted by the oracle on update (rounding only).
uint256 constant SQRT_PRICE_TOLERANCE_BPS = 1;

// ---------------------------------------------------------------------------------------------------------------
// Codes
// ---------------------------------------------------------------------------------------------------------------

// Why a swap got the fee it got (SwapClassified.reason, SwapRecord.feeReason).
uint8 constant FEE_REASON_BASE = 0; // trigger returned ≤ 1x
uint8 constant FEE_REASON_SURCHARGED = 1; // trigger returned > 1x
uint8 constant FEE_REASON_ORACLE_FAILED = 2; // no code / revert / wrong length / out of gas / invalid values
uint8 constant FEE_REASON_ORACLE_STALE = 3; // age > maxOracleAge
uint8 constant FEE_REASON_TRIGGER_FAILED = 4;
uint8 constant FEE_REASON_SURCHARGE_PAUSED = 5; // guardian pause or kill state

// Alert codes (ICuratedHook.Alert).
uint8 constant ALERT_ORACLE_AGE = 1; // age > oracleAlertAge
uint8 constant ALERT_ORACLE_STALE = 2; // age > maxOracleAge
uint8 constant ALERT_ORACLE_FAILED = 3;
uint8 constant ALERT_TRIGGER_FAILED = 4;
uint8 constant ALERT_RISK_FAILED = 5;
uint8 constant ALERT_POOL_ORACLE_DEVIATION = 6;

// RiskUpdate.flags bits.
uint256 constant RISK_FLAG_HEDGE_NEEDED = 1 << 0; // |gap| > band → HedgeIntent
uint256 constant RISK_FLAG_LEFT_RANGE = 1 << 1; // tick moved out of the active range this swap → OutOfRange

// Range re-centre methods (ARCHITECTURE §7).
uint8 constant RECENTRE_METHOD_A = 0; // remove → external swap → re-add centred (default)
uint8 constant RECENTRE_METHOD_B = 1; // one-sided re-centre (behind a flag; off by default)

// RedeemRequest.status.
uint8 constant REQUEST_NONE = 0;
uint8 constant REQUEST_PENDING = 1;
uint8 constant REQUEST_CLAIMABLE = 2;
uint8 constant REQUEST_CLAIMED = 3;

// Guardian surcharge modes (GuardianState.surchargeMode), Route v1 §5.
uint8 constant SURCHARGE_MODE_NORMAL = 0; // trigger multiplier up to HookConfig.maxMultiplierWad (k = 2.0)
uint8 constant SURCHARGE_MODE_REDUCED = 1; // kept share of flagged volume < 75% for 2 weeks → k capped at 1.5
uint8 constant SURCHARGE_MODE_OFF = 2; // kept share < 50% → surcharge off (base fee for every swap)

// Guardian flag ids for IGuardian.setBy (design/changes/F1.md).
uint8 constant GUARDIAN_FLAG_SURCHARGE_REDUCED = 1; // the NORMAL → REDUCED step
uint8 constant GUARDIAN_FLAG_SURCHARGE_OFF = 2; // the REDUCED → OFF step
uint8 constant GUARDIAN_FLAG_FALLBACK = 3;
uint8 constant GUARDIAN_FLAG_DEPOSITS = 4;
uint8 constant GUARDIAN_FLAG_EXIT = 5; // always SET_BY_MULTISIG or SET_BY_NONE (only GUARDIAN_ROLE enters exit)

// Provenance values returned by IGuardian.setBy.
uint8 constant SET_BY_NONE = 0;
uint8 constant SET_BY_MONITOR = 1;
uint8 constant SET_BY_MULTISIG = 2; // a GUARDIAN_ROLE holder on the Guardian (a caller with both roles counts as this)
