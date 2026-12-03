// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_TRIGGER_FAILED,
    Position,
    RISK_FLAG_HEDGE_NEEDED,
    RISK_FLAG_LEFT_RANGE,
    RiskState,
    RiskUpdate,
    SwapRecord
} from "./interfaces/CuratedTypes.sol";
import {ICuratedHook} from "./interfaces/ICuratedHook.sol";
import {IRiskEngine} from "./interfaces/IRiskEngine.sol";
import {HedgeBand} from "./libraries/HedgeBand.sol";
import {LPMath} from "./libraries/LPMath.sol";

/// @title RiskEngine — cheap per-swap accumulators, Δ_book and hedge band (ARCHITECTURE §2, §4, §10; BACKLOG C2)
/// @notice Called by the hook after every swap through `SafeCall.callExact` with the `riskGas` cap; returns exactly
///         192 bytes (`RiskUpdate`). Keeps cumulative flagged/unflagged volume and fees and oracle-age counters, and
///         computes Δ_book from the single position the strategy pushes. σ_fee, σ_1h and r are computed off-chain by
///         the monitor (G4) from these counters; kill flags live in the Guardian (F4).
/// @dev GAS. `recordSwap` reads five packed slots (S0–S4) and writes three (S1–S3); one position, no loops, no book
///      functions. Budget: ≤ 38k in-cap and ≤ 40k caller-side, cold, worst case (test/gas/RiskEngineGas.t.sol).
///      SENTINELS. `bind` writes non-zero sentinels into S1, S2 and S3 so the first swap pays non-zero → non-zero
///      writes like every later swap (a zero → non-zero write costs ~17k more per slot). Every counter and flow starts
///      at 1 and `riskState()` reports it net of that 1; `lastSqrtPriceX96 == PRICE_NONE` (1, below
///      `TickMath.MIN_SQRT_PRICE`) means "no swap recorded yet".
///      ROUNDING (review checklist §2). Δ_book rounds up (risk). The capital behind the band rounds down, so the band
///      errs small (hedge sooner). Volumes and fees are accounting and round down.
///      WIRING (owner decision, C2). The deploy sequence (design/sequences.md S1) creates this contract before the hook
///      and the strategy, so the deployer — holding DEFAULT_ADMIN_ROLE — calls `bind` once, checks the bound addresses
///      through the views, then hands admin to the timelock and renounces. `bind` cannot run twice; before it,
///      `recordSwap` reverts `RiskEngine__NotHook` (no hook is bound), which the hook's fail-open path absorbs.
contract RiskEngine is IRiskEngine, AccessControl {
    // ------------------------------------------------------------------ storage layout (packed)

    /// @dev S0, read on every swap, written by `bind` and the timelock setters.
    struct Config {
        address hook; // 160
        uint64 bandEthPer10kWad; // 64: ≤ 1e18
        uint32 oracleAlertAge; // 32: seconds
    }

    /// @dev S1, read and written on every swap. Counters start at COUNT_SENTINEL.
    struct Counters {
        uint40 swapCount;
        uint40 flaggedSwapCount;
        uint40 oracleAlertCount;
        uint40 oracleStaleCount;
        uint40 failOpenCount;
        uint32 lastUpdate; // timestamp of the last recorded swap
        int24 lastTick; // tick after the last recorded swap
    }

    /// @dev S2, read and written on every swap. USDC, 1e6 (2^64 − 1 ≈ $1.8e13 each). Start at FLOW_SENTINEL.
    struct Flows {
        uint64 flaggedVolumeUsdc;
        uint64 unflaggedVolumeUsdc;
        uint64 flaggedFeesUsdc;
        uint64 unflaggedFeesUsdc;
    }

    /// @dev S3, read and written on every swap (price); hedge written by the reporter.
    struct PriceHedge {
        uint160 lastSqrtPriceX96; // PRICE_NONE until the first swap
        int96 hedgePosition; // ETH, 1e18 (±3.9e10 ETH)
    }

    /// @dev S4, read on every swap, written by the strategy.
    struct PositionPacked {
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        uint80 idleEth; // wei (≤ 1.2M ETH)
    }

    Config internal _config; // S0
    Counters internal _counters; // S1
    Flows internal _flows; // S2
    PriceHedge internal _priceHedge; // S3
    PositionPacked internal _position; // S4
    address public strategyManager; // off the swap path
    address public hedgeReporter; // off the swap path

    // ------------------------------------------------------------------ constants

    uint40 internal constant COUNT_SENTINEL = 1;
    uint64 internal constant FLOW_SENTINEL = 1;
    uint160 internal constant PRICE_NONE = 1;

    /// @notice Default hedge band per $10K (ARCHITECTURE §10, §12).
    uint256 public constant DEFAULT_BAND_ETH_PER_10K = 0.5e18;
    /// @notice Default oracle alert age (s): between the 300 s heartbeat and the 360 s hard limit, so a normal
    ///         heartbeat delay does not alert (ARCHITECTURE v1.5 §6, owner decision in C2).
    uint256 public constant DEFAULT_ORACLE_ALERT_AGE = 330;
    /// @notice Hedge band per $10K bounds (ARCHITECTURE §12: 0.5–1.0 ETH).
    uint256 public constant MIN_BAND_ETH_PER_10K = 0.5e18;
    uint256 public constant MAX_BAND_ETH_PER_10K = 1e18;
    /// @dev $10K in USDC × 1e18.
    uint256 internal constant TEN_K_USDC_WAD = 10_000e18;

    // ------------------------------------------------------------------ events and errors (beyond IRiskEngine)

    event Bound(address indexed hook, address indexed strategyManager, address indexed hedgeReporter);
    /// @notice Must equal the hook's `HookConfig.oracleAlertAge` (D5 asserts it).
    event OracleAlertAgeSet(uint256 oracleAlertAge);

    error RiskEngine__AlreadyBound();
    error RiskEngine__ZeroAddress();

    /// @param admin Initial DEFAULT_ADMIN_ROLE holder: the deployer, who calls `bind` and then hands admin to the
    ///        TimelockController (Roles.sol) and renounces.
    /// @param bandEthPer10kWad_ Hedge band per $10K of LP capital (default DEFAULT_BAND_ETH_PER_10K = 0.5e18).
    /// @param oracleAlertAge_ Seconds, > 0; must match the hook's `HookConfig.oracleAlertAge` (default
    ///        DEFAULT_ORACLE_ALERT_AGE = 330). `bind` checks it against the hook's `maxOracleAge`.
    constructor(address admin, uint256 bandEthPer10kWad_, uint256 oracleAlertAge_) {
        if (admin == address(0)) revert RiskEngine__ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setHedgeBand(bandEthPer10kWad_);
        _setOracleAlertAge(oracleAlertAge_);
    }

    // ------------------------------------------------------------------ wiring

    /// @notice One-time binding of the hook, the strategy and the hedge reporter (DEFAULT_ADMIN_ROLE). Also writes the
    ///         non-zero storage sentinels so the first swap stays within the gas budget. Reverts
    ///         `RiskEngine__ParameterOutOfBounds` unless `oracleAlertAge < hook.config().maxOracleAge` (owner rule:
    ///         heartbeat < oracleAlertAge < maxOracleAge; the lower bound and equality with the hook's own
    ///         `oracleAlertAge` are asserted in D5 and the deploy script).
    function bind(address hook_, address strategyManager_, address hedgeReporter_)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        if (_config.hook != address(0)) revert RiskEngine__AlreadyBound();
        if (hook_ == address(0) || strategyManager_ == address(0) || hedgeReporter_ == address(0)) {
            revert RiskEngine__ZeroAddress();
        }
        _checkAlertAgeBelowHookMax(hook_, _config.oracleAlertAge);
        _config.hook = hook_;
        strategyManager = strategyManager_;
        hedgeReporter = hedgeReporter_;
        _counters = Counters({
            swapCount: COUNT_SENTINEL,
            flaggedSwapCount: COUNT_SENTINEL,
            oracleAlertCount: COUNT_SENTINEL,
            oracleStaleCount: COUNT_SENTINEL,
            failOpenCount: COUNT_SENTINEL,
            lastUpdate: 0,
            lastTick: 0
        });
        _flows = Flows(FLOW_SENTINEL, FLOW_SENTINEL, FLOW_SENTINEL, FLOW_SENTINEL);
        _priceHedge.lastSqrtPriceX96 = PRICE_NONE;
        emit Bound(hook_, strategyManager_, hedgeReporter_);
    }

    /// @notice The bound hook (address(0) until bound). `strategyManager()` and `hedgeReporter()` are public too.
    function hook() external view returns (address) {
        return _config.hook;
    }

    // ------------------------------------------------------------------ hook path

    /// @inheritdoc IRiskEngine
    function recordSwap(SwapRecord calldata record) external returns (RiskUpdate memory update) {
        Config memory cfg = _config;
        if (msg.sender != cfg.hook) revert IRiskEngine.RiskEngine__NotHook(msg.sender);
        Counters memory k = _counters;
        Flows memory f = _flows;
        PositionPacked memory pos = _position;
        int256 hedge = _priceHedge.hedgePosition;

        // Flagged / unflagged volume (USDC side, exact) and LP fee in USDC.
        uint256 volume = _abs(record.amount1);
        uint256 fee = _feeUsdc(record);
        if (record.flagged) {
            k.flaggedSwapCount += 1;
            f.flaggedVolumeUsdc += _u64(volume);
            f.flaggedFeesUsdc += _u64(fee);
        } else {
            f.unflaggedVolumeUsdc += _u64(volume);
            f.unflaggedFeesUsdc += _u64(fee);
        }

        // Oracle-age and fail-open counters.
        uint8 reason = record.feeReason;
        if (reason == FEE_REASON_ORACLE_FAILED || reason == FEE_REASON_TRIGGER_FAILED) k.failOpenCount += 1;
        if (reason == FEE_REASON_ORACLE_STALE) k.oracleStaleCount += 1;
        if (reason != FEE_REASON_ORACLE_FAILED && record.oracleAge > cfg.oracleAlertAge) k.oracleAlertCount += 1;

        // Δ_book, band and flags from the single pushed position.
        uint256 flags = 0;
        (uint256 deltaPos, uint256 capitalWad) = _positionDeltaAndCapital(pos, record.sqrtPriceX96After);
        int256 deltaBook = SafeCast.toInt256(deltaPos + pos.idleEth);
        uint256 band = FullMath.mulDiv(cfg.bandEthPer10kWad, capitalWad, TEN_K_USDC_WAD);
        // Single source of truth for the band rule (C3): |Δ_book + hedge| > band.
        if (HedgeBand.isNeeded(deltaBook, hedge, band)) flags |= RISK_FLAG_HEDGE_NEEDED;
        // Left the range this swap: in [tickLower, tickUpper) after the previous swap, outside now.
        if (
            pos.liquidity != 0 && k.swapCount > COUNT_SENTINEL && _inRange(pos, k.lastTick)
                && !_inRange(pos, record.tickAfter)
        ) flags |= RISK_FLAG_LEFT_RANGE;

        k.swapCount += 1;
        // forge-lint: disable-next-line(unsafe-typecast) — whole-second timestamps fit uint32 until 2106.
        k.lastUpdate = uint32(block.timestamp);
        k.lastTick = record.tickAfter;
        _counters = k;
        _flows = f;
        _priceHedge.lastSqrtPriceX96 = record.sqrtPriceX96After;

        update = RiskUpdate({
            deltaBook: deltaBook,
            hedgePosition: hedge,
            band: band,
            tickLower: pos.tickLower,
            tickUpper: pos.tickUpper,
            flags: flags
        });
    }

    // ------------------------------------------------------------------ state pushes

    /// @inheritdoc IRiskEngine
    /// @dev `position.salt` is not stored (the strategy owns one position). A zero-liquidity position contributes no Δ.
    function setPosition(Position calldata position, uint256 idleEth) external {
        if (msg.sender != strategyManager) revert IRiskEngine.RiskEngine__NotStrategyManager(msg.sender);
        if (
            position.liquidity != 0
                && (position.tickLower >= position.tickUpper
                    || position.tickLower < TickMath.MIN_TICK
                    || position.tickUpper > TickMath.MAX_TICK)
        ) revert RiskEngine__ParameterOutOfBounds();
        if (idleEth > type(uint80).max) revert RiskEngine__ParameterOutOfBounds();
        _position = PositionPacked({
            tickLower: position.tickLower,
            tickUpper: position.tickUpper,
            liquidity: position.liquidity,
            // forge-lint: disable-next-line(unsafe-typecast) — idleEth ≤ type(uint80).max, checked above.
            idleEth: uint80(idleEth)
        });
        emit PositionSet(position.tickLower, position.tickUpper, position.liquidity, idleEth);
    }

    /// @inheritdoc IRiskEngine
    function setHedgePosition(int256 hedgePosition) external {
        if (msg.sender != hedgeReporter) revert IRiskEngine.RiskEngine__NotHedgeReporter(msg.sender);
        if (hedgePosition < type(int96).min || hedgePosition > type(int96).max) {
            revert RiskEngine__ParameterOutOfBounds();
        }
        // forge-lint: disable-next-line(unsafe-typecast) — range checked above.
        _priceHedge.hedgePosition = int96(hedgePosition);
        emit HedgePositionSet(hedgePosition);
    }

    // ------------------------------------------------------------------ views

    /// @inheritdoc IRiskEngine
    /// @dev Counters and flows net of their sentinels. `deltaBook` is Δ_book at the last recorded pool price (0 before
    ///      the first swap: no pool price yet).
    function riskState() external view returns (RiskState memory s) {
        Counters memory k = _counters;
        Flows memory f = _flows;
        s.swapCount = _net(k.swapCount);
        s.flaggedSwapCount = _net(k.flaggedSwapCount);
        s.flaggedVolumeUsdc = _net(f.flaggedVolumeUsdc);
        s.unflaggedVolumeUsdc = _net(f.unflaggedVolumeUsdc);
        s.flaggedFeesUsdc = _net(f.flaggedFeesUsdc);
        s.unflaggedFeesUsdc = _net(f.unflaggedFeesUsdc);
        s.oracleAlertCount = _net(k.oracleAlertCount);
        s.oracleStaleCount = _net(k.oracleStaleCount);
        s.failOpenCount = _net(k.failOpenCount);
        uint160 last = _priceHedge.lastSqrtPriceX96;
        s.deltaBook = last > PRICE_NONE ? _deltaBookAt(last) : int256(0);
        s.hedgePosition = _priceHedge.hedgePosition;
        s.lastUpdate = k.lastUpdate;
    }

    /// @inheritdoc IRiskEngine
    /// @dev Position Δ rounded up (risk) + idle ETH.
    function deltaBookAt(uint160 sqrtPriceX96) external view returns (int256) {
        return _deltaBookAt(sqrtPriceX96);
    }

    /// @inheritdoc IRiskEngine
    /// @dev At the last recorded pool price; capital = LP position value, rounded down (ARCHITECTURE §10: per $10K
    ///      of LP capital in range). 0 before the first swap.
    function hedgeBand() external view returns (uint256) {
        uint160 last = _priceHedge.lastSqrtPriceX96;
        if (last <= PRICE_NONE) return 0;
        (, uint256 capitalWad) = _positionDeltaAndCapital(_position, last);
        return FullMath.mulDiv(_config.bandEthPer10kWad, capitalWad, TEN_K_USDC_WAD);
    }

    /// @inheritdoc IRiskEngine
    function bandEthPer10kWad() external view returns (uint256) {
        return _config.bandEthPer10kWad;
    }

    /// @notice Oracle age (s) above which a swap counts as an oracle alert; equals the hook's `oracleAlertAge`.
    function oracleAlertAge() external view returns (uint256) {
        return _config.oracleAlertAge;
    }

    /// @notice The stored position (salt not kept) and idle ETH.
    function storedPosition()
        external
        view
        returns (int24 tickLower, int24 tickUpper, uint128 liquidity, uint256 idleEth)
    {
        PositionPacked memory p = _position;
        return (p.tickLower, p.tickUpper, p.liquidity, p.idleEth);
    }

    // ------------------------------------------------------------------ parameters (timelock)

    /// @inheritdoc IRiskEngine
    function setHedgeBand(uint256 bandEthPer10kWad_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setHedgeBand(bandEthPer10kWad_);
    }

    /// @notice Timelock: set the oracle alert age (s). > 0 and fits uint32; once bound, also < the hook's
    ///         `maxOracleAge`. Must be changed together with the hook's `HookConfig.oracleAlertAge`.
    function setOracleAlertAge(uint256 oracleAlertAge_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        address h = _config.hook;
        if (h != address(0)) _checkAlertAgeBelowHookMax(h, oracleAlertAge_);
        _setOracleAlertAge(oracleAlertAge_);
    }

    function _setHedgeBand(uint256 b) internal {
        if (b < MIN_BAND_ETH_PER_10K || b > MAX_BAND_ETH_PER_10K) revert RiskEngine__ParameterOutOfBounds();
        // forge-lint: disable-next-line(unsafe-typecast) — b ≤ MAX_BAND_ETH_PER_10K (1e18) < 2^64, checked above.
        _config.bandEthPer10kWad = uint64(b);
        emit HedgeBandSet(b);
    }

    function _setOracleAlertAge(uint256 a) internal {
        if (a == 0 || a > type(uint32).max) revert RiskEngine__ParameterOutOfBounds();
        // forge-lint: disable-next-line(unsafe-typecast) — a ≤ type(uint32).max, checked above.
        _config.oracleAlertAge = uint32(a);
        emit OracleAlertAgeSet(a);
    }

    /// @dev Owner rule: the alert must be able to fire before hard staleness (alert age < the hook's maxOracleAge).
    function _checkAlertAgeBelowHookMax(address hook_, uint256 alertAge) internal view {
        if (alertAge >= ICuratedHook(hook_).config().maxOracleAge) revert RiskEngine__ParameterOutOfBounds();
    }

    // ------------------------------------------------------------------ internals

    /// @dev Position Δ (ETH wei, rounded up) and value (USDC × 1e18, rounded down) at `sqrtPriceX96`.
    function _positionDeltaAndCapital(PositionPacked memory pos, uint160 sqrtPriceX96)
        internal
        pure
        returns (uint256 deltaPos, uint256 capitalWad)
    {
        if (pos.liquidity == 0) return (0, 0);
        uint160 sa = TickMath.getSqrtPriceAtTick(pos.tickLower);
        uint160 sb = TickMath.getSqrtPriceAtTick(pos.tickUpper);
        (deltaPos,) = LPMath.amountsRawAt(sqrtPriceX96, sa, sb, pos.liquidity, true);
        (uint256 a0, uint256 a1) = LPMath.amountsRawAt(sqrtPriceX96, sa, sb, pos.liquidity, false);
        capitalWad =
            FullMath.mulDiv(a0, LPMath.priceWadFromSqrtPriceX96(sqrtPriceX96), 1e18) + a1 * LPMath.USDC_RAW_TO_WAD;
    }

    function _deltaBookAt(uint160 sqrtPriceX96) internal view returns (int256) {
        PositionPacked memory pos = _position;
        (uint256 deltaPos,) = _positionDeltaAndCapital(pos, sqrtPriceX96);
        return SafeCast.toInt256(deltaPos + pos.idleEth);
    }

    /// @dev LP fee in USDC (1e6), rounded down: v4 charges the LP fee on the input amount. ETH-paid fees are valued at
    ///      the oracle price, or at the pool price after the swap if the oracle read failed (oraclePrice == 0).
    function _feeUsdc(SwapRecord calldata r) internal pure returns (uint256) {
        if (r.zeroForOne) {
            uint256 feeWei = FullMath.mulDiv(_abs(r.amount0), r.feePips, 1e6);
            uint256 price = r.oraclePrice != 0 ? r.oraclePrice : LPMath.priceWadFromSqrtPriceX96(r.sqrtPriceX96After);
            return FullMath.mulDiv(feeWei, price, 1e30); // wei × (USDC/ETH × 1e18) → USDC × 1e6
        }
        return FullMath.mulDiv(_abs(r.amount1), r.feePips, 1e6);
    }

    /// @dev Checked narrowing for the per-swap flows (a single swap above 2^64 − 1 USDC units reverts → fail-open).
    function _u64(uint256 v) internal pure returns (uint64) {
        if (v > type(uint64).max) revert RiskEngine__ParameterOutOfBounds();
        // forge-lint: disable-next-line(unsafe-typecast) — checked above.
        return uint64(v);
    }

    function _inRange(PositionPacked memory pos, int24 tick) internal pure returns (bool) {
        return pos.tickLower <= tick && tick < pos.tickUpper;
    }

    function _net(uint256 v) internal pure returns (uint256) {
        return v == 0 ? 0 : v - 1;
    }

    function _abs(int256 v) internal pure returns (uint256) {
        // forge-lint: disable-next-line(unsafe-typecast) — sign checked; −type(int256).min reverts (checked math).
        return v < 0 ? uint256(-v) : uint256(v);
    }
}
