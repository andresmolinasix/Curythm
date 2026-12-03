// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {OracleState, WAD} from "./interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";

/// @title GapTrigger — surcharge swaps whose pool quote beats the oracle by more than the fee plus δ (ARCHITECTURE §5)
/// @notice Research Step 4 (§3 pre-registered d, §3b exploratory x = d − fee; `c2_swaps.py`, `c8_step4.py`):
///             d = −sign(q) · (P_pool − P_ref) / P_ref        q = ETH received by the trader
///             x = d − fee                                     surcharge (m = k) iff x > δ (strict), else 1x
///         With token0 = ETH: an ETH buy (`zeroForOne == false`, q > 0) has d = (P_ref − P_pool) / P_ref; an ETH
///         sell (`zeroForOne == true`, q < 0) has d = (P_pool − P_ref) / P_ref. d > 0 means the trader buys below /
///         sells above the reference before fees; x > 0 means the trade is profitable against the reference after
///         fees.
///         - P_pool: the pool's pre-swap price, from the `sqrtPriceX96` argument (USDC per ETH, 1e18).
///         - P_ref: `oracle.price` (Binance ETHUSDT ÷ smoothed USDCUSDT, 1e18), the reference the research used.
///           `oracle.sqrtPriceX96` is not used: it may differ from `price` by up to 1 bp, the scale of δ.
///         - fee: `baseFeePips`, the pool's LP base fee. It MUST equal `HookConfig.baseFee` (fixed per pool in v1,
///           ARCHITECTURE §12; D1/D5 assert it at registration). The protocol fee is assumed 0 on our pool, so the
///           LP base fee is the whole fee the research's `fee_rate` stands for.
///         - δ: signed, in pips (1e6 = 100%), the same unit as the fee. No default (ARCHITECTURE §12: TBD by
///           pre-registration); set at construction and by the timelock within [MIN_DELTA_PIPS, MAX_DELTA_PIPS].
///         Price age (ARCHITECTURE v1.5 §6): `oracle.price` can be up to 360 s old (heartbeat + slack; the hook
///         rejects older), but deviation pushes keep it within 10 bps of the market. P_ref can therefore be off by up
///         to ~10 bps, which is the same order as δ and the fee: x is only as precise as that band.
/// @dev Uses OpenZeppelin `Math.mulDiv` (same floor result as v4 `FullMath.mulDiv`) for the same coverage reason as
///      `MAX_LP_FEE`.
///      FAIL-OPEN: `multiplier` is view, makes no external calls, never reverts for any input, and reads one
///      storage slot. Invalid inputs (`sqrtPriceX96 == 0`, `price == 0`, `price > MAX_PRICE`) return 1x.
///      Exact comparison: x > δ ⇔ diff · 1e6 > (fee + δ) · P_ref, with diff = P_ref − P_pool (buy) or
///      P_pool − P_ref (sell), in int256 (no division, no overflow for any input once price ≤ MAX_PRICE: P_pool <
///      2^229, diff · 1e6 < 2^249, |(fee + δ) · P_ref| < 2^149). The only rounding is P_pool = ⌊⌊s²/2^96⌋ · 1e30/2^96⌋,
///      at most ~13 units of 1e-18 USDC per ETH low (relative error ≈ 4e-21 at 3,000 USDC/ETH).
contract GapTrigger is IToxicityTrigger, AccessControl {
    // ------------------------------------------------------------------ bounds
    /// @notice δ bounds in pips: −10 … +20 bps (owner decision, ARCHITECTURE §12). Wider values need a proposal.
    int256 public constant MIN_DELTA_PIPS = -1_000;
    int256 public constant MAX_DELTA_PIPS = 2_000;
    uint256 public constant MIN_K_WAD = WAD;
    uint256 public constant MAX_K_WAD = 2e18; // k > 2 needs a proposal (ARCHITECTURE §12)
    /// @notice Oracle prices above this (≈ 3.4e20 USDC per ETH) are treated as invalid; keeps the maths in int256.
    uint256 public constant MAX_PRICE = type(uint128).max;
    /// @notice v4 `LPFeeLibrary.MAX_LP_FEE` (100 %), copied rather than imported: importing any v4-core file makes
    ///         `forge coverage` drop this file's line hits (v4-core compiles under its own compiler profile).
    ///         `GapTriggerTest.test_maxLpFee_matchesV4` pins the value.
    uint256 public constant MAX_LP_FEE = 1_000_000;

    uint256 internal constant Q96 = 1 << 96;
    uint256 internal constant PIPS = 1e6;

    // ------------------------------------------------------------------ events
    event DeltaSet(int256 deltaPips);
    event MultiplierSet(uint256 kWad);

    // ------------------------------------------------------------------ errors
    error GapTrigger__InvalidDelta(int256 deltaPips);
    error GapTrigger__InvalidMultiplier(uint256 kWad);
    error GapTrigger__InvalidBaseFee(uint256 baseFeePips);
    error GapTrigger__ZeroAdmin();

    /// @dev Packed into one slot so `multiplier` costs a single SLOAD.
    struct Params {
        int128 deltaPips;
        uint128 kWad;
    }

    /// @notice The pool's LP base fee in pips; must equal `HookConfig.baseFee`.
    uint256 public immutable baseFeePips;

    Params private _params;

    /// @param admin Receives DEFAULT_ADMIN_ROLE (the TimelockController in production).
    /// @param baseFeePips_ LP base fee in pips, in [1, MAX_LP_FEE]; must equal `HookConfig.baseFee`.
    /// @param deltaPips_ δ in pips, in [MIN_DELTA_PIPS, MAX_DELTA_PIPS]. No default.
    /// @param kWad_ Multiplier in WAD, in [1e18, 2e18].
    constructor(address admin, uint256 baseFeePips_, int256 deltaPips_, uint256 kWad_) {
        if (admin == address(0)) revert GapTrigger__ZeroAdmin();
        if (baseFeePips_ == 0 || baseFeePips_ > MAX_LP_FEE) {
            revert GapTrigger__InvalidBaseFee(baseFeePips_);
        }
        baseFeePips = baseFeePips_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setDelta(deltaPips_);
        _setMultiplier(kWad_);
    }

    // ------------------------------------------------------------------ IToxicityTrigger

    /// @inheritdoc IToxicityTrigger
    function multiplier(bool zeroForOne, int256, uint160 sqrtPriceX96, OracleState calldata oracle)
        external
        view
        returns (uint256 multiplierWad)
    {
        uint256 ref = oracle.price;
        if (sqrtPriceX96 == 0 || ref == 0 || ref > MAX_PRICE) return WAD;
        Params memory p = _params;

        // casts are safe: poolPrice < 2^229 and ref ≤ 2^128 (see contract @dev).
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 pool = int256(poolPrice(sqrtPriceX96));
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 r = int256(ref);
        int256 diff = zeroForOne ? pool - r : r - pool;
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 threshold = int256(baseFeePips) + p.deltaPips;
        // forge-lint: disable-next-line(unsafe-typecast)
        return diff * int256(PIPS) > threshold * r ? p.kWad : WAD;
    }

    // ------------------------------------------------------------------ views

    /// @notice Pool price in USDC per ETH, 1e18, from a v4 sqrtPriceX96 (token0 = ETH 18 dec, token1 = USDC 6 dec):
    ///         ⌊⌊s² / 2^96⌋ · 1e30 / 2^96⌋. Never reverts for any uint160 (result < 2^229).
    function poolPrice(uint160 sqrtPriceX96) public pure returns (uint256) {
        return Math.mulDiv(Math.mulDiv(sqrtPriceX96, sqrtPriceX96, Q96), 1e30, Q96);
    }

    /// @notice δ in pips.
    function deltaPips() external view returns (int256) {
        return _params.deltaPips;
    }

    /// @notice Multiplier k in WAD.
    function kWad() external view returns (uint256) {
        return _params.kWad;
    }

    // ------------------------------------------------------------------ parameters (timelock)

    function setDelta(int256 newDeltaPips) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setDelta(newDeltaPips);
    }

    function setMultiplier(uint256 newKWad) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setMultiplier(newKWad);
    }

    // ------------------------------------------------------------------ internal

    function _setDelta(int256 d) private {
        if (d < MIN_DELTA_PIPS || d > MAX_DELTA_PIPS) revert GapTrigger__InvalidDelta(d);
        // forge-lint: disable-next-line(unsafe-typecast)
        _params.deltaPips = int128(d);
        emit DeltaSet(d);
    }

    function _setMultiplier(uint256 k) private {
        if (k < MIN_K_WAD || k > MAX_K_WAD) revert GapTrigger__InvalidMultiplier(k);
        // forge-lint: disable-next-line(unsafe-typecast)
        _params.kWad = uint128(k);
        emit MultiplierSet(k);
    }
}
