// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

/// @title FailureModes — makes a mock misbehave the ways the hook's fail-open path must survive (ARCHITECTURE §5)
/// @dev "No code" is not a mode: use an address without code (e.g. makeAddr). Note that a staticcall to an address
///      without code SUCCEEDS with empty return data, which is why the hook checks the exact return length.
abstract contract FailureModes {
    enum Mode {
        Normal,
        Revert, // revert with data
        RevertEmpty, // revert without data
        EmptyReturn, // succeed, return 0 bytes
        ShortReturn, // succeed, return the normal payload minus 1 byte
        LongReturn, // succeed, return the normal payload plus 32 bytes
        BurnGas, // consume all forwarded gas (out-of-gas in the callee)
        ReturnBomb // succeed, return RETURNBOMB_SIZE bytes (the caller must not copy them)
    }

    uint256 internal constant RETURNBOMB_SIZE = 64 * 1024;

    error MockFailure();

    Mode public mode;

    function setMode(Mode m) external {
        mode = m;
    }

    /// @dev Call at the top of a mocked function with the ABI-encoded normal return value. Returns normally only in
    ///      Mode.Normal; every other mode reverts, burns gas, or ends the call with a raw (wrong-length) return.
    function _applyFailure(bytes memory normal) internal view {
        Mode m = mode;
        if (m == Mode.Normal) return;
        if (m == Mode.Revert) revert MockFailure();
        if (m == Mode.RevertEmpty) {
            assembly ("memory-safe") {
                revert(0, 0)
            }
        }
        if (m == Mode.BurnGas) {
            uint256 sink;
            while (true) {
                sink = uint256(keccak256(abi.encode(sink)));
            }
        }

        bytes memory out;
        if (m == Mode.ShortReturn) {
            out = normal;
            if (out.length > 0) {
                assembly ("memory-safe") {
                    mstore(out, sub(mload(out), 1)) // drop the last byte in place
                }
            }
        } else if (m == Mode.LongReturn) {
            out = abi.encodePacked(normal, bytes32(uint256(0xdead)));
        } else if (m == Mode.ReturnBomb) {
            out = new bytes(RETURNBOMB_SIZE);
        } // EmptyReturn: out stays empty
        assembly ("memory-safe") {
            return(add(out, 32), mload(out))
        }
    }
}
