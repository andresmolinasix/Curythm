// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

import {OracleState, WAD} from "./interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";
import {TriggerRules} from "./libraries/TriggerRules.sol";

/// @title CounterMoveDiscount — fee discount for swaps against a recent large move (ARCHITECTURE §5; exploratory, OFF)
/// @notice Research Step 4: flow against a recent > 5 bps move pays the LP (+9.4 / +7.5 bps), the mirror image of the
///         surcharged with-move flow. Returns `discountWad` (≤ 1x) when the rule is enabled, the oracle's last move
///         qualifies (direction ±1, `sizeBps > moveBps`, age ≤ `window`, the same rule as TimeWindowTrigger) and the
///         swap trades AGAINST it (up-move → ETH sells `zeroForOne == true`; down-move → ETH buys); otherwise 1x.
///         OFF by default: deployed disabled with discountWad = 1x; while disabled it always returns 1x.
///         The hook clamps the resulting fee to [minFee, maxFee], so minFee floors any discount.
/// @dev FAIL-OPEN: view, no external calls, never reverts for any input, one SLOAD. A last move the rule cannot
///      evaluate (direction ∉ {±1}, timestamp 0) does not fire. Parameters are set by DEFAULT_ADMIN_ROLE (timelock)
///      within ARCHITECTURE §12 bounds: W ∈ {1, 2, 5, 12} s, moveBps ∈ [1, 50], discountWad ∈ [0.8, 1.0]
///      (owner decision).
contract CounterMoveDiscount is IToxicityTrigger, AccessControl {
    uint256 public constant DEFAULT_WINDOW = 12;
    uint256 public constant DEFAULT_MOVE_BPS = 5;
    uint256 public constant DEFAULT_DISCOUNT_WAD = WAD;

    uint256 public constant MIN_MOVE_BPS = 1;
    uint256 public constant MAX_MOVE_BPS = 50;
    uint256 public constant MIN_DISCOUNT_WAD = 0.8e18;
    uint256 public constant MAX_DISCOUNT_WAD = WAD;

    event EnabledSet(bool enabled);
    event WindowSet(uint256 window);
    event MoveBpsSet(uint256 moveBps);
    event DiscountSet(uint256 discountWad);

    error CounterMoveDiscount__InvalidWindow(uint256 window);
    error CounterMoveDiscount__InvalidMoveBps(uint256 moveBps);
    error CounterMoveDiscount__InvalidDiscount(uint256 discountWad);
    error CounterMoveDiscount__ZeroAdmin();

    /// @dev One slot.
    struct Params {
        bool enabled;
        uint8 window;
        uint8 moveBps;
        uint64 discountWad;
    }

    Params private _params;

    /// @param admin Receives DEFAULT_ADMIN_ROLE (the TimelockController in production). Deploys disabled with the
    ///        defaults W = 12 s, moveBps = 5, discountWad = 1e18.
    constructor(address admin) {
        if (admin == address(0)) revert CounterMoveDiscount__ZeroAdmin();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setWindow(DEFAULT_WINDOW);
        _setMoveBps(DEFAULT_MOVE_BPS);
        _setDiscount(DEFAULT_DISCOUNT_WAD);
        emit EnabledSet(false);
    }

    /// @inheritdoc IToxicityTrigger
    function multiplier(bool zeroForOne, int256, uint160, OracleState calldata oracle)
        external
        view
        returns (uint256 multiplierWad)
    {
        Params memory p = _params;
        if (!p.enabled) return WAD;
        int256 dir = TriggerRules.qualifyingMove(oracle.lastMove, block.timestamp, p.window, p.moveBps);
        return TriggerRules.againstMove(zeroForOne, dir) ? p.discountWad : WAD;
    }

    // ------------------------------------------------------------------ views

    function enabled() external view returns (bool) {
        return _params.enabled;
    }

    function window() external view returns (uint256) {
        return _params.window;
    }

    function moveBps() external view returns (uint256) {
        return _params.moveBps;
    }

    function discountWad() external view returns (uint256) {
        return _params.discountWad;
    }

    /// @notice True if `w` is an allowed window: {1, 2, 5, 12} s.
    function isAllowedWindow(uint256 w) public pure returns (bool) {
        return w == 1 || w == 2 || w == 5 || w == 12;
    }

    // ------------------------------------------------------------------ parameters (timelock)

    function setEnabled(bool on) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _params.enabled = on;
        emit EnabledSet(on);
    }

    function setWindow(uint256 newWindow) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setWindow(newWindow);
    }

    function setMoveBps(uint256 newMoveBps) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setMoveBps(newMoveBps);
    }

    function setDiscount(uint256 newDiscountWad) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setDiscount(newDiscountWad);
    }

    function _setWindow(uint256 w) private {
        if (!isAllowedWindow(w)) revert CounterMoveDiscount__InvalidWindow(w);
        // forge-lint: disable-next-line(unsafe-typecast)
        _params.window = uint8(w);
        emit WindowSet(w);
    }

    function _setMoveBps(uint256 m) private {
        if (m < MIN_MOVE_BPS || m > MAX_MOVE_BPS) revert CounterMoveDiscount__InvalidMoveBps(m);
        // forge-lint: disable-next-line(unsafe-typecast)
        _params.moveBps = uint8(m);
        emit MoveBpsSet(m);
    }

    function _setDiscount(uint256 d) private {
        if (d < MIN_DISCOUNT_WAD || d > MAX_DISCOUNT_WAD) revert CounterMoveDiscount__InvalidDiscount(d);
        // forge-lint: disable-next-line(unsafe-typecast)
        _params.discountWad = uint64(d);
        emit DiscountSet(d);
    }
}
