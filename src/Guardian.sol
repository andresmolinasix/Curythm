// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

import {
    GUARDIAN_FLAG_DEPOSITS,
    GUARDIAN_FLAG_EXIT,
    GUARDIAN_FLAG_FALLBACK,
    GUARDIAN_FLAG_SURCHARGE_OFF,
    GUARDIAN_FLAG_SURCHARGE_REDUCED,
    GuardianState,
    SET_BY_MONITOR,
    SET_BY_MULTISIG,
    SET_BY_NONE,
    SURCHARGE_MODE_NORMAL,
    SURCHARGE_MODE_OFF,
    SURCHARGE_MODE_REDUCED
} from "./interfaces/CuratedTypes.sol";
import {ICuratedHook} from "./interfaces/ICuratedHook.sol";
import {ICuratedVault} from "./interfaces/ICuratedVault.sol";
import {IGuardian} from "./interfaces/IGuardian.sol";
import {IStrategyManager} from "./interfaces/IStrategyManager.sol";
import {Roles} from "./interfaces/Roles.sol";

/// @title Guardian — the four independent emergency flags, with provenance (F3)
/// @notice The only GUARDIAN_ROLE holder on the hook, the StrategyManager and the vault (design/roles.md). On this
///         contract: GUARDIAN_ROLE = the guardian multisig, MONITOR_ROLE = the monitor bot, DEFAULT_ADMIN_ROLE = the
///         timelock. Rules (design/changes/F1.md §2, approved 2026-12-03):
///         - **Tighten**: the multisig or the monitor, one call per flag; `enterExit` the multisig only. Each call
///           records who set the flag (each surcharge step separately; `setBy`) and applies its action to the target
///           in the same transaction. A target call that reverts reverts the whole call: the flag and its target never
///           disagree (T21). Re-asserting a set flag reverts for everyone.
///         - **Relax**: the timelock always; the multisig only when every step being cleared was set by the monitor;
///           the monitor never. Leaving exit mode: the timelock only. Otherwise
///           `AccessControlUnauthorizedAccount(caller, DEFAULT_ADMIN_ROLE)`.
///         - **Keepers**: the multisig revokes (never grants) KEEPER_ROLE on the strategy and the vault at once.
///         A caller holding both GUARDIAN_ROLE and MONITOR_ROLE counts as the multisig (SET_BY_MULTISIG).
/// @dev Target calls are plain calls that bubble reverts: this contract is not on the swap path, so SafeCall's
///      fail-open rule (hook call-outs) does not apply. Effects are written before the target calls.
contract Guardian is IGuardian, AccessControl {
    /// @notice Upper bound (exclusive) of the reduced multiplier: the hook's maximum cap (FeeClamp, 2.0).
    uint256 public constant MAX_REDUCED_MULTIPLIER_WAD = 2e18;
    /// @notice Lower bound of the reduced multiplier: no surcharge (1.0).
    uint256 public constant MIN_REDUCED_MULTIPLIER_WAD = 1e18;
    /// @notice Default reduced multiplier (Route v1 §5: k = 1.5).
    uint256 public constant DEFAULT_REDUCED_MULTIPLIER_WAD = 1.5e18;

    ICuratedHook public immutable hook;
    IStrategyManager public immutable strategy;
    ICuratedVault public immutable vault;

    /// @dev The flags and their provenance (SET_BY_*), one slot.
    struct Flags {
        uint8 surchargeMode;
        bool fallbackActive;
        bool depositsPaused;
        bool exitMode;
        uint8 byReduced;
        uint8 byOff;
        uint8 byFallback;
        uint8 byDeposits;
        uint8 byExit;
    }

    /// @dev The hook cap before the REDUCED step and the cap the Guardian applied, one slot.
    struct Caps {
        uint128 saved;
        uint128 applied;
    }

    Flags internal _f;
    Caps internal _caps;
    uint256 public reducedMultiplierWad;

    /// @notice Relax to NORMAL restored the hook cap saved at the REDUCED step.
    event MaxMultiplierRestored(uint256 savedMaxMultiplierWad);
    /// @notice Relax to NORMAL left the hook cap alone: the timelock changed it after the Guardian applied its value.
    event MaxMultiplierRestoreSkipped(uint256 hookMaxMultiplierWad, uint256 appliedMaxMultiplierWad);

    /// @notice `unpauseDeposits` while exit mode is on (exit implies paused deposits; leave exit first, timelock).
    error Guardian__ExitModeActive();
    error Guardian__ZeroAddress();

    /// @param admin Initial DEFAULT_ADMIN_ROLE holder (the deployer during S1; then the timelock).
    /// @param hook_ The CuratedHook. @param strategy_ The StrategyManager. @param vault_ The CuratedVault.
    /// @param reducedMultiplierWad_ Cap applied in REDUCED, in [1e18, 2e18) (default 1.5e18).
    constructor(
        address admin,
        ICuratedHook hook_,
        IStrategyManager strategy_,
        ICuratedVault vault_,
        uint256 reducedMultiplierWad_
    ) {
        if (
            admin == address(0) || address(hook_) == address(0) || address(strategy_) == address(0)
                || address(vault_) == address(0)
        ) revert Guardian__ZeroAddress();
        _checkReduced(reducedMultiplierWad_);
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        hook = hook_;
        strategy = strategy_;
        vault = vault_;
        reducedMultiplierWad = reducedMultiplierWad_;
        emit ReducedMultiplierSet(reducedMultiplierWad_);
    }

    // ================================================================== views

    /// @inheritdoc IGuardian
    function state() external view returns (GuardianState memory) {
        Flags memory f = _f;
        return GuardianState(f.surchargeMode, f.fallbackActive, f.depositsPaused, f.exitMode);
    }

    /// @inheritdoc IGuardian
    function surchargeMode() external view returns (uint8) {
        return _f.surchargeMode;
    }

    /// @inheritdoc IGuardian
    function fallbackActive() external view returns (bool) {
        return _f.fallbackActive;
    }

    /// @inheritdoc IGuardian
    function depositsPaused() external view returns (bool) {
        return _f.depositsPaused;
    }

    /// @inheritdoc IGuardian
    function exitMode() external view returns (bool) {
        return _f.exitMode;
    }

    /// @inheritdoc IGuardian
    function setBy(uint8 flag) external view returns (uint8) {
        Flags memory f = _f;
        if (flag == GUARDIAN_FLAG_SURCHARGE_REDUCED) return f.byReduced;
        if (flag == GUARDIAN_FLAG_SURCHARGE_OFF) return f.byOff;
        if (flag == GUARDIAN_FLAG_FALLBACK) return f.byFallback;
        if (flag == GUARDIAN_FLAG_DEPOSITS) return f.byDeposits;
        if (flag == GUARDIAN_FLAG_EXIT) return f.byExit;
        revert Guardian__InvalidFlag(flag);
    }

    /// @notice Hook cap saved at the REDUCED step and the cap the Guardian applied (both 0 when NORMAL).
    function savedCaps() external view returns (uint256 saved, uint256 applied) {
        return (_caps.saved, _caps.applied);
    }

    // ================================================================== tighten

    /// @inheritdoc IGuardian
    /// @dev NORMAL → REDUCED saves the hook's cap and applies min(reducedMultiplierWad, cap); → OFF pauses the
    ///      surcharge. NORMAL → OFF applies and records both steps.
    function tightenSurcharge(uint8 mode, bytes32 reason) external {
        uint8 by = _tightenerProvenance();
        if (mode > SURCHARGE_MODE_OFF) revert Guardian__InvalidSurchargeMode(mode);
        uint8 from = _f.surchargeMode;
        if (mode <= from) revert Guardian__NotTightening(from, mode);

        bool doReduce = from == SURCHARGE_MODE_NORMAL;
        uint256 target;
        if (doReduce) {
            uint256 cap = hook.config().maxMultiplierWad;
            uint256 reduced = reducedMultiplierWad;
            target = reduced < cap ? reduced : cap;
            // forge-lint: disable-next-line(unsafe-typecast) — hook caps and the reduced value are ≤ 2e18.
            _caps = Caps(uint128(cap), uint128(target));
            _f.byReduced = by;
        }
        if (mode == SURCHARGE_MODE_OFF) _f.byOff = by;
        _f.surchargeMode = mode;
        emit SurchargeModeSet(from, mode, reason);

        if (doReduce) hook.setMaxMultiplier(target);
        if (mode == SURCHARGE_MODE_OFF) hook.setSurchargePaused(true);
    }

    /// @inheritdoc IGuardian
    function activateFallback(bytes32 reason) external {
        uint8 by = _tightenerProvenance();
        if (_f.fallbackActive) revert Guardian__AlreadySet();
        (_f.fallbackActive, _f.byFallback) = (true, by);
        emit FallbackActiveSet(true, reason);
        strategy.setFallbackActive(true);
    }

    /// @inheritdoc IGuardian
    function pauseDeposits(bytes32 reason) external {
        uint8 by = _tightenerProvenance();
        if (_f.depositsPaused) revert Guardian__AlreadySet();
        (_f.depositsPaused, _f.byDeposits) = (true, by);
        emit DepositsPausedSet(true, reason);
        vault.setDepositsPaused(true);
    }

    /// @inheritdoc IGuardian
    /// @dev If deposits are not already paused, pauses them with provenance MULTISIG; if they are, their provenance is
    ///      unchanged (they cannot be unpaused while in exit mode anyway).
    function enterExit(bytes32 reason) external onlyRole(Roles.GUARDIAN_ROLE) {
        if (_f.exitMode) revert Guardian__AlreadySet();
        (_f.exitMode, _f.byExit) = (true, SET_BY_MULTISIG);
        bool pauseNow = !_f.depositsPaused;
        if (pauseNow) (_f.depositsPaused, _f.byDeposits) = (true, SET_BY_MULTISIG);
        emit ExitModeSet(true, reason);
        if (pauseNow) emit DepositsPausedSet(true, reason);

        strategy.setExitMode(true);
        if (pauseNow) vault.setDepositsPaused(true);
    }

    /// @inheritdoc IGuardian
    function revokeKeeper(address keeper, bytes32 reason) external onlyRole(Roles.GUARDIAN_ROLE) {
        if (keeper == address(0)) revert Guardian__ParameterOutOfBounds();
        emit KeeperRevoked(keeper, msg.sender, reason);
        strategy.revokeKeeper(keeper);
        vault.revokeKeeper(keeper);
    }

    // ================================================================== relax

    /// @inheritdoc IGuardian
    /// @dev OFF → REDUCED unpauses the surcharge. → NORMAL restores the cap saved at the REDUCED step **only if** the
    ///      hook's cap still equals the cap the Guardian applied (`MaxMultiplierRestored`); if the timelock changed it
    ///      since, its value is kept (`MaxMultiplierRestoreSkipped`).
    function relaxSurcharge(uint8 mode, bytes32 reason) external {
        bool isAdmin = _relaxerIsAdmin();
        if (mode > SURCHARGE_MODE_OFF) revert Guardian__InvalidSurchargeMode(mode);
        Flags memory f = _f;
        if (mode >= f.surchargeMode) revert Guardian__NotRelaxing(f.surchargeMode, mode);

        bool clearOff = f.surchargeMode == SURCHARGE_MODE_OFF;
        bool clearReduced = mode == SURCHARGE_MODE_NORMAL;
        if (!isAdmin) {
            bool monitorSet =
                (!clearOff || f.byOff == SET_BY_MONITOR) && (!clearReduced || f.byReduced == SET_BY_MONITOR);
            if (!monitorSet) revert AccessControlUnauthorizedAccount(msg.sender, DEFAULT_ADMIN_ROLE);
        }

        if (clearOff) _f.byOff = SET_BY_NONE;
        Caps memory caps = _caps;
        if (clearReduced) {
            _f.byReduced = SET_BY_NONE;
            delete _caps;
        }
        _f.surchargeMode = mode;
        emit SurchargeModeSet(f.surchargeMode, mode, reason);

        if (clearOff) hook.setSurchargePaused(false);
        if (clearReduced) {
            uint256 hookCap = hook.config().maxMultiplierWad;
            if (hookCap == caps.applied) {
                emit MaxMultiplierRestored(caps.saved);
                hook.setMaxMultiplier(caps.saved);
            } else {
                emit MaxMultiplierRestoreSkipped(hookCap, caps.applied);
            }
        }
    }

    /// @inheritdoc IGuardian
    function deactivateFallback(bytes32 reason) external {
        bool isAdmin = _relaxerIsAdmin();
        if (!_f.fallbackActive) revert Guardian__AlreadySet();
        if (!isAdmin && _f.byFallback != SET_BY_MONITOR) {
            revert AccessControlUnauthorizedAccount(msg.sender, DEFAULT_ADMIN_ROLE);
        }
        (_f.fallbackActive, _f.byFallback) = (false, SET_BY_NONE);
        emit FallbackActiveSet(false, reason);
        strategy.setFallbackActive(false);
    }

    /// @inheritdoc IGuardian
    /// @dev Reverts `Guardian__ExitModeActive` while exit mode is on, whoever calls (leave exit first, timelock).
    function unpauseDeposits(bytes32 reason) external {
        bool isAdmin = _relaxerIsAdmin();
        if (!_f.depositsPaused) revert Guardian__AlreadySet();
        if (_f.exitMode) revert Guardian__ExitModeActive();
        if (!isAdmin && _f.byDeposits != SET_BY_MONITOR) {
            revert AccessControlUnauthorizedAccount(msg.sender, DEFAULT_ADMIN_ROLE);
        }
        (_f.depositsPaused, _f.byDeposits) = (false, SET_BY_NONE);
        emit DepositsPausedSet(false, reason);
        vault.setDepositsPaused(false);
    }

    /// @inheritdoc IGuardian
    /// @dev Deposits stay paused; unpausing them is a separate relax.
    function leaveExit(bytes32 reason) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (!_f.exitMode) revert Guardian__AlreadySet();
        (_f.exitMode, _f.byExit) = (false, SET_BY_NONE);
        emit ExitModeSet(false, reason);
        strategy.setExitMode(false);
    }

    /// @inheritdoc IGuardian
    /// @dev In [1e18, 2e18). Applied at the next NORMAL → REDUCED step only, never to a REDUCED state already in force;
    ///      to lower the hook's cap now, the timelock calls `hook.setMaxMultiplier` directly.
    function setReducedMultiplier(uint256 reducedMultiplierWad_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _checkReduced(reducedMultiplierWad_);
        reducedMultiplierWad = reducedMultiplierWad_;
        emit ReducedMultiplierSet(reducedMultiplierWad_);
    }

    // ================================================================== internal

    /// @dev Provenance of a tightening caller: GUARDIAN_ROLE → MULTISIG (also when it holds MONITOR_ROLE too);
    ///      MONITOR_ROLE → MONITOR; else AccessControlUnauthorizedAccount(caller, GUARDIAN_ROLE).
    function _tightenerProvenance() internal view returns (uint8) {
        if (hasRole(Roles.GUARDIAN_ROLE, msg.sender)) return SET_BY_MULTISIG;
        if (hasRole(Roles.MONITOR_ROLE, msg.sender)) return SET_BY_MONITOR;
        revert AccessControlUnauthorizedAccount(msg.sender, Roles.GUARDIAN_ROLE);
    }

    /// @dev A relaxing caller must be the timelock (true) or a GUARDIAN_ROLE holder (false; the provenance check
    ///      follows). Anyone else, the monitor included: AccessControlUnauthorizedAccount(caller, DEFAULT_ADMIN_ROLE).
    function _relaxerIsAdmin() internal view returns (bool) {
        if (hasRole(DEFAULT_ADMIN_ROLE, msg.sender)) return true;
        if (hasRole(Roles.GUARDIAN_ROLE, msg.sender)) return false;
        revert AccessControlUnauthorizedAccount(msg.sender, DEFAULT_ADMIN_ROLE);
    }

    function _checkReduced(uint256 m) internal pure {
        if (m < MIN_REDUCED_MULTIPLIER_WAD || m >= MAX_REDUCED_MULTIPLIER_WAD) revert Guardian__ParameterOutOfBounds();
    }
}
