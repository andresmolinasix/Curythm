// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

import {OracleState, WAD} from "./interfaces/CuratedTypes.sol";
import {IToxicityTrigger} from "./interfaces/IToxicityTrigger.sol";

/// @title TimeWindowTrigger — surcharge swaps that trade with a recent large oracle move (ARCHITECTURE §5, default)
/// @notice Returns `k` when all of the following hold, otherwise 1x (`WAD`):
///         - the oracle recorded a last move (`lastMove.timestamp != 0`) with direction +1 or -1;
///         - its size is strictly greater than `moveBps` (research: "a > 5 bps 1 s move", `c1_reference.py`);
///         - its age `block.timestamp - lastMove.timestamp` is at most `window` seconds (inclusive, as in the Step 6
///           panel `age <= W`); a move timestamped in the future (allowed by the oracle's `maxFutureDrift`) counts
///           as age 0;
///         - the swap trades in the move's direction (token0 = ETH): after an up-move ETH buys
///           (`zeroForOne == false`), after a down-move ETH sells (`zeroForOne == true`).
///         Any other `direction` value (0 or out of range) returns 1x. Sender- and size-blind: `amountSpecified` and
///         `sqrtPriceX96` are ignored.
/// @dev FAIL-OPEN: `multiplier` is view, makes no external calls, never reverts for any input, and reads a single
///      storage slot (bounded gas, well inside `HookConfig.triggerGas`). Parameters are set by DEFAULT_ADMIN_ROLE
///      (the TimelockController) within ARCHITECTURE §12 bounds: W ∈ {1, 2, 5, 12} s, k ∈ [1.0, 2.0],
///      moveBps ∈ [1, 50] bps (owner decision). Lowering the effective k in an emergency is the hook's job
///      (`maxMultiplierWad`, guardian surcharge mode), not this contract's.
contract TimeWindowTrigger is IToxicityTrigger, AccessControl {
    // ------------------------------------------------------------------ defaults (Route v1)
    uint256 public constant DEFAULT_WINDOW = 12;
    uint256 public constant DEFAULT_MOVE_BPS = 5;
    uint256 public constant DEFAULT_K_WAD = 2e18;

    // ------------------------------------------------------------------ bounds
    uint256 public constant MIN_K_WAD = WAD;
    uint256 public constant MAX_K_WAD = 2e18; // k > 2 needs a proposal (ARCHITECTURE §12)
    uint256 public constant MIN_MOVE_BPS = 1;
    uint256 public constant MAX_MOVE_BPS = 50; // owner decision (ARCHITECTURE §12)

    // ------------------------------------------------------------------ events
    event WindowSet(uint256 window);
    event MoveBpsSet(uint256 moveBps);
    event MultiplierSet(uint256 kWad);

    // ------------------------------------------------------------------ errors
    error TimeWindowTrigger__InvalidWindow(uint256 window);
    error TimeWindowTrigger__InvalidMoveBps(uint256 moveBps);
    error TimeWindowTrigger__InvalidMultiplier(uint256 kWad);
    error TimeWindowTrigger__ZeroAdmin();

    /// @dev Packed into one slot so `multiplier` costs a single SLOAD.
    struct Params {
        uint64 window; // seconds
        uint64 moveBps; // strict threshold on lastMove.sizeBps
        uint128 kWad; // multiplier applied to flagged swaps
    }

    Params private _params;

    /// @param admin Receives DEFAULT_ADMIN_ROLE (the TimelockController in production).
    /// @param window_ W in seconds, one of {1, 2, 5, 12}.
    /// @param moveBps_ Move-size threshold in bps (strictly exceeded), in [MIN_MOVE_BPS, MAX_MOVE_BPS] = [1, 50].
    /// @param kWad_ Multiplier in WAD, in [1e18, 2e18].
    constructor(address admin, uint256 window_, uint256 moveBps_, uint256 kWad_) {
        if (admin == address(0)) revert TimeWindowTrigger__ZeroAdmin();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setWindow(window_);
        _setMoveBps(moveBps_);
        _setMultiplier(kWad_);
    }

    // ------------------------------------------------------------------ IToxicityTrigger

    /// @inheritdoc IToxicityTrigger
    function multiplier(bool zeroForOne, int256, uint160, OracleState calldata oracle)
        external
        view
        returns (uint256 multiplierWad)
    {
        Params memory p = _params;
        uint256 moveTs = oracle.lastMove.timestamp;
        int256 direction = oracle.lastMove.direction;

        // Direction must be exactly +1 (up → buys, !zeroForOne) or -1 (down → sells, zeroForOne).
        bool with_ = (direction == 1 && !zeroForOne) || (direction == -1 && zeroForOne);
        if (!with_ || moveTs == 0 || oracle.lastMove.sizeBps <= p.moveBps) return WAD;

        // Future timestamps count as age 0; no subtraction underflow for any input.
        if (moveTs < block.timestamp && block.timestamp - moveTs > p.window) return WAD;
        return p.kWad;
    }

    // ------------------------------------------------------------------ parameters (timelock)

    /// @notice W in seconds.
    function window() external view returns (uint256) {
        return _params.window;
    }

    /// @notice Move-size threshold in bps; a move qualifies when `sizeBps > moveBps`.
    function moveBps() external view returns (uint256) {
        return _params.moveBps;
    }

    /// @notice Multiplier k in WAD.
    function kWad() external view returns (uint256) {
        return _params.kWad;
    }

    function setWindow(uint256 newWindow) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setWindow(newWindow);
    }

    function setMoveBps(uint256 newMoveBps) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setMoveBps(newMoveBps);
    }

    function setMultiplier(uint256 newKWad) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setMultiplier(newKWad);
    }

    /// @notice True if `w` is an allowed window: {1, 2, 5, 12} s (the Step 6 grid).
    function isAllowedWindow(uint256 w) public pure returns (bool) {
        return w == 1 || w == 2 || w == 5 || w == 12;
    }

    // ------------------------------------------------------------------ internal

    function _setWindow(uint256 w) private {
        if (!isAllowedWindow(w)) revert TimeWindowTrigger__InvalidWindow(w);
        _params.window = uint64(w);
        emit WindowSet(w);
    }

    function _setMoveBps(uint256 m) private {
        if (m < MIN_MOVE_BPS || m > MAX_MOVE_BPS) revert TimeWindowTrigger__InvalidMoveBps(m);
        _params.moveBps = uint64(m);
        emit MoveBpsSet(m);
    }

    function _setMultiplier(uint256 k) private {
        if (k < MIN_K_WAD || k > MAX_K_WAD) revert TimeWindowTrigger__InvalidMultiplier(k);
        _params.kWad = uint128(k);
        emit MultiplierSet(k);
    }
}
