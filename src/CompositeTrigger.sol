// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

import {OracleState, WAD} from "./interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";
import {TriggerRules} from "./libraries/TriggerRules.sol";

/// @title CompositeTrigger — TimeWindow, Gap and CounterMove rules in one trigger (ARCHITECTURE §5, owner rule)
/// @notice Three rules, each with its own enable flag and parameters, evaluated inside this contract:
///         - TimeWindow (surcharge, = TimeWindowTrigger B1): a qualifying last move (direction ±1,
///           `sizeBps > moveBps`, age ≤ W) and the swap trades WITH it → `twK`.
///         - Gap (surcharge, = GapTrigger B2): x = d − fee > δ → `gapK`.
///         - CounterMove (discount, = CounterMoveDiscount): a qualifying last move and the swap trades AGAINST it →
///           `cmDiscount` (≤ 1x).
///         Combination (owner decision): if any enabled surcharge rule fires → the max of their k; else if the enabled
///         discount rule fires → `cmDiscount`; else 1x. A surcharged swap is never discounted. A rule that cannot
///         evaluate (zero/invalid price or sqrtPrice, a last move with direction ∉ {±1} or timestamp 0) does not
///         fire, also not as a discount.
///         Defaults: TimeWindow ON (W = 12 s, moveBps = 5, k = 2.0); Gap OFF (δ is a required constructor argument
///         with no default; k = 2.0); CounterMove OFF (W = 12 s, moveBps = 5, discount = 1.0).
///         Gap inputs: P_pool from the `sqrtPriceX96` argument, P_ref = `oracle.price` (up to 360 s old, within the
///         10 bps deviation band, ARCHITECTURE v1.5), fee = immutable `baseFeePips`, which must equal
///         `HookConfig.baseFee` (protocol fee assumed 0).
/// @dev FAIL-OPEN: view, no external calls (no sub-trigger calls), never reverts for any input, one SLOAD (all
///      parameters packed in one slot). Bounds (ARCHITECTURE §12, owner decisions): W ∈ {1, 2, 5, 12} s,
///      moveBps ∈ [1, 50], k ∈ [1.0, 2.0], δ ∈ [−1_000, 2_000] pips, discount ∈ [0.8, 1.0]. Set by DEFAULT_ADMIN_ROLE
///      (timelock), one setter per rule.
contract CompositeTrigger is IToxicityTrigger, AccessControl {
    // ------------------------------------------------------------------ defaults
    uint256 public constant DEFAULT_WINDOW = 12;
    uint256 public constant DEFAULT_MOVE_BPS = 5;
    uint256 public constant DEFAULT_K_WAD = 2e18;
    uint256 public constant DEFAULT_DISCOUNT_WAD = WAD;

    // ------------------------------------------------------------------ bounds
    uint256 public constant MIN_MOVE_BPS = 1;
    uint256 public constant MAX_MOVE_BPS = 50;
    uint256 public constant MIN_K_WAD = WAD;
    uint256 public constant MAX_K_WAD = 2e18;
    int256 public constant MIN_DELTA_PIPS = -1_000;
    int256 public constant MAX_DELTA_PIPS = 2_000;
    uint256 public constant MIN_DISCOUNT_WAD = 0.8e18;
    uint256 public constant MAX_DISCOUNT_WAD = WAD;
    /// @notice v4 `LPFeeLibrary.MAX_LP_FEE`, pinned by a unit test (as in GapTrigger).
    uint256 public constant MAX_LP_FEE = 1_000_000;

    uint8 internal constant TW_ON = 1;
    uint8 internal constant GAP_ON = 2;
    uint8 internal constant CM_ON = 4;

    // ------------------------------------------------------------------ events
    event TimeWindowRuleSet(bool enabled, uint256 window, uint256 moveBps, uint256 kWad);
    event GapRuleSet(bool enabled, int256 deltaPips, uint256 kWad);
    event CounterMoveRuleSet(bool enabled, uint256 window, uint256 moveBps, uint256 discountWad);

    // ------------------------------------------------------------------ errors
    error CompositeTrigger__InvalidWindow(uint256 window);
    error CompositeTrigger__InvalidMoveBps(uint256 moveBps);
    error CompositeTrigger__InvalidMultiplier(uint256 kWad);
    error CompositeTrigger__InvalidDelta(int256 deltaPips);
    error CompositeTrigger__InvalidDiscount(uint256 discountWad);
    error CompositeTrigger__InvalidBaseFee(uint256 baseFeePips);
    error CompositeTrigger__ZeroAdmin();

    /// @dev One slot (248 bits).
    struct Params {
        uint8 flags; // TW_ON | GAP_ON | CM_ON
        uint8 twWindow;
        uint8 twMoveBps;
        uint64 twK;
        int16 gapDelta;
        uint64 gapK;
        uint8 cmWindow;
        uint8 cmMoveBps;
        uint64 cmDiscount;
    }

    /// @notice The pool's LP base fee in pips; must equal `HookConfig.baseFee`.
    uint256 public immutable baseFeePips;

    Params private _params;

    /// @param admin Receives DEFAULT_ADMIN_ROLE (the TimelockController in production).
    /// @param baseFeePips_ LP base fee in pips, in [1, MAX_LP_FEE]; must equal `HookConfig.baseFee`.
    /// @param gapDeltaPips_ δ for the Gap rule, in [MIN_DELTA_PIPS, MAX_DELTA_PIPS]. Required, no default.
    constructor(address admin, uint256 baseFeePips_, int256 gapDeltaPips_) {
        if (admin == address(0)) revert CompositeTrigger__ZeroAdmin();
        if (baseFeePips_ == 0 || baseFeePips_ > MAX_LP_FEE) revert CompositeTrigger__InvalidBaseFee(baseFeePips_);
        baseFeePips = baseFeePips_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setTimeWindowRule(true, DEFAULT_WINDOW, DEFAULT_MOVE_BPS, DEFAULT_K_WAD);
        _setGapRule(false, gapDeltaPips_, DEFAULT_K_WAD);
        _setCounterMoveRule(false, DEFAULT_WINDOW, DEFAULT_MOVE_BPS, DEFAULT_DISCOUNT_WAD);
    }

    // ------------------------------------------------------------------ IToxicityTrigger

    /// @inheritdoc IToxicityTrigger
    function multiplier(bool zeroForOne, int256, uint160 sqrtPriceX96, OracleState calldata oracle)
        external
        view
        returns (uint256 multiplierWad)
    {
        Params memory p = _params;
        bool surcharged = false;
        multiplierWad = WAD;

        if (p.flags & TW_ON != 0) {
            int256 dir = TriggerRules.qualifyingMove(oracle.lastMove, block.timestamp, p.twWindow, p.twMoveBps);
            if (TriggerRules.withMove(zeroForOne, dir)) {
                surcharged = true;
                multiplierWad = p.twK;
            }
        }
        if (
            p.flags & GAP_ON != 0
                && TriggerRules.gapExceeds(zeroForOne, sqrtPriceX96, oracle.price, baseFeePips, p.gapDelta)
        ) {
            surcharged = true;
            if (p.gapK > multiplierWad) multiplierWad = p.gapK;
        }
        if (surcharged) return multiplierWad;

        if (p.flags & CM_ON != 0) {
            int256 dir = TriggerRules.qualifyingMove(oracle.lastMove, block.timestamp, p.cmWindow, p.cmMoveBps);
            if (TriggerRules.againstMove(zeroForOne, dir)) return p.cmDiscount;
        }
        return WAD;
    }

    // ------------------------------------------------------------------ views

    /// @notice TimeWindow rule: (enabled, W, moveBps, k).
    function timeWindowRule() external view returns (bool enabled, uint256 window, uint256 moveBps, uint256 kWad) {
        Params memory p = _params;
        return (p.flags & TW_ON != 0, p.twWindow, p.twMoveBps, p.twK);
    }

    /// @notice Gap rule: (enabled, δ, k).
    function gapRule() external view returns (bool enabled, int256 deltaPips, uint256 kWad) {
        Params memory p = _params;
        return (p.flags & GAP_ON != 0, p.gapDelta, p.gapK);
    }

    /// @notice CounterMove rule: (enabled, W, moveBps, discount).
    function counterMoveRule()
        external
        view
        returns (bool enabled, uint256 window, uint256 moveBps, uint256 discountWad)
    {
        Params memory p = _params;
        return (p.flags & CM_ON != 0, p.cmWindow, p.cmMoveBps, p.cmDiscount);
    }

    /// @notice True if `w` is an allowed window: {1, 2, 5, 12} s.
    function isAllowedWindow(uint256 w) public pure returns (bool) {
        return w == 1 || w == 2 || w == 5 || w == 12;
    }

    // ------------------------------------------------------------------ parameters (timelock)

    function setTimeWindowRule(bool on, uint256 window, uint256 moveBps, uint256 kWad)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        _setTimeWindowRule(on, window, moveBps, kWad);
    }

    function setGapRule(bool on, int256 deltaPips, uint256 kWad) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setGapRule(on, deltaPips, kWad);
    }

    function setCounterMoveRule(bool on, uint256 window, uint256 moveBps, uint256 discountWad)
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
    {
        _setCounterMoveRule(on, window, moveBps, discountWad);
    }

    // ------------------------------------------------------------------ internal

    function _checkMove(uint256 w, uint256 m) private pure {
        if (!isAllowedWindow(w)) revert CompositeTrigger__InvalidWindow(w);
        if (m < MIN_MOVE_BPS || m > MAX_MOVE_BPS) revert CompositeTrigger__InvalidMoveBps(m);
    }

    function _checkK(uint256 k) private pure {
        if (k < MIN_K_WAD || k > MAX_K_WAD) revert CompositeTrigger__InvalidMultiplier(k);
    }

    function _setFlag(uint8 flag, bool on) private {
        _params.flags = on ? _params.flags | flag : _params.flags & ~flag;
    }

    // Casts below are safe: every value was bounds-checked first (W ≤ 12, moveBps ≤ 50, k and discount ≤ 2e18 <
    // 2^64, |δ| ≤ 2_000).
    function _setTimeWindowRule(bool on, uint256 w, uint256 m, uint256 k) private {
        _checkMove(w, m);
        _checkK(k);
        _setFlag(TW_ON, on);
        // forge-lint: disable-next-line(unsafe-typecast)
        (_params.twWindow, _params.twMoveBps, _params.twK) = (uint8(w), uint8(m), uint64(k));
        emit TimeWindowRuleSet(on, w, m, k);
    }

    function _setGapRule(bool on, int256 d, uint256 k) private {
        if (d < MIN_DELTA_PIPS || d > MAX_DELTA_PIPS) revert CompositeTrigger__InvalidDelta(d);
        _checkK(k);
        _setFlag(GAP_ON, on);
        // forge-lint: disable-next-line(unsafe-typecast)
        (_params.gapDelta, _params.gapK) = (int16(d), uint64(k));
        emit GapRuleSet(on, d, k);
    }

    function _setCounterMoveRule(bool on, uint256 w, uint256 m, uint256 disc) private {
        _checkMove(w, m);
        if (disc < MIN_DISCOUNT_WAD || disc > MAX_DISCOUNT_WAD) revert CompositeTrigger__InvalidDiscount(disc);
        _setFlag(CM_ON, on);
        // forge-lint: disable-next-line(unsafe-typecast)
        (_params.cmWindow, _params.cmMoveBps, _params.cmDiscount) = (uint8(w), uint8(m), uint64(disc));
        emit CounterMoveRuleSet(on, w, m, disc);
    }
}
