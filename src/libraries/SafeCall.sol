// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title SafeCall — gas-capped external calls with exact-length, bounded-copy returns (ARCHITECTURE §5)
/// @notice The "excessively safe call" pattern used for every call the hook makes to the oracle, the trigger and the
///         RiskEngine:
///         1. Revert `SafeCall__InsufficientGas` unless the caller can forward the full `gasCap` (EIP-150 forwards at
///            most 63/64 of the remaining gas). A swapper therefore cannot send a gas limit that starves the callee
///            and turns a correct oracle/trigger into a "failure" that fails open to the base fee.
///         2. Call with no output buffer, so the callee's return data is never copied implicitly (no returnbomb).
///         3. `ok` only if the call succeeded AND `returndatasize() == expectedLength`.
///         4. Copy exactly `expectedLength` bytes, and only when `ok`.
///         A target without code succeeds with empty return data, so it yields `ok == false` for any non-zero
///         `expectedLength`.
library SafeCall {
    /// @notice The caller cannot forward `gasCap` to the callee.
    error SafeCall__InsufficientGas(uint256 gasLeft, uint256 required);

    /// @dev Gas spent around the call itself (cold account access 2,600 + memory and opcodes), kept on top of the cap.
    uint256 internal constant CALL_OVERHEAD = 5_000;

    /// @notice Minimum `gasleft()` needed before a call that forwards `gasCap`.
    function requiredGas(uint256 gasCap) internal pure returns (uint256) {
        return gasCap * 64 / 63 + CALL_OVERHEAD;
    }

    /// @notice STATICCALL `target` with `data`, forwarding exactly `gasCap`.
    /// @return ok True iff the call succeeded and returned exactly `expectedLength` bytes.
    /// @return ret The return data when `ok` (length `expectedLength`); empty otherwise.
    function staticcallExact(address target, uint256 gasCap, bytes memory data, uint256 expectedLength)
        internal
        view
        returns (bool ok, bytes memory ret)
    {
        _checkGas(gasCap);
        assembly ("memory-safe") {
            let success := staticcall(gasCap, target, add(data, 32), mload(data), 0, 0)
            ok := and(success, eq(returndatasize(), expectedLength))
        }
        ret = _copy(ok, expectedLength);
    }

    /// @notice CALL `target` with `data` (no value), forwarding exactly `gasCap`. Same return rules as staticcallExact.
    function callExact(address target, uint256 gasCap, bytes memory data, uint256 expectedLength)
        internal
        returns (bool ok, bytes memory ret)
    {
        _checkGas(gasCap);
        assembly ("memory-safe") {
            let success := call(gasCap, target, 0, add(data, 32), mload(data), 0, 0)
            ok := and(success, eq(returndatasize(), expectedLength))
        }
        ret = _copy(ok, expectedLength);
    }

    function _checkGas(uint256 gasCap) private view {
        uint256 required = requiredGas(gasCap);
        uint256 left = gasleft();
        if (left < required) revert SafeCall__InsufficientGas(left, required);
    }

    /// @dev Copies exactly `len` bytes of the last call's return data. Only called with `len == returndatasize()`.
    function _copy(bool ok, uint256 len) private pure returns (bytes memory ret) {
        if (!ok) return ret;
        ret = new bytes(len);
        assembly ("memory-safe") {
            returndatacopy(add(ret, 32), 0, len)
        }
    }
}
