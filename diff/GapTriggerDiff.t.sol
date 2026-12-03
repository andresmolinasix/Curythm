// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";

import {GapTrigger} from "../src/GapTrigger.sol";
import {LastMove, OracleState, WAD} from "../src/interfaces/CuratedTypes.sol";

/// @notice B2 differential fuzz: GapTrigger vs test/reference/gap.py through `vm.ffi`.
/// @dev Lives in diff/, the test folder of the `diff` profile (ffi on): `FOUNDRY_PROFILE=diff forge test`. The
///      interpreter comes from $PYTHON (default `python3`).
///      - flagInt (Python on the contract's integer path): must match exactly, for any input.
///      - flagExact (exact rationals, no rounding): must match for realistic prices; the only rounding on-chain is the
///        pool price floor (~13 units of 1e-18 USDC/ETH), so a mismatch needs a tie within ~1e-20 relative.
///      - poolPrice: must match exactly.
contract GapTriggerDiffTest is Test {
    string internal python;
    address internal admin = makeAddr("timelock");

    function setUp() public {
        python = vm.envOr("PYTHON", string("python3"));
    }

    function _py(bool zeroForOne, uint160 s, uint256 price, uint256 fee, int256 delta)
        internal
        returns (bool flagInt, bool flagExact, uint256 poolPrice)
    {
        string[] memory cmd = new string[](9);
        (cmd[0], cmd[1], cmd[2], cmd[3]) = (python, "-I", "test/reference/gap.py", "flag");
        (cmd[4], cmd[5], cmd[6]) = (zeroForOne ? "1" : "0", vm.toString(uint256(s)), vm.toString(price));
        (cmd[7], cmd[8]) = (vm.toString(fee), vm.toString(delta));
        (uint256 fi, uint256 fe, uint256 pp) = abi.decode(vm.ffi(cmd), (uint256, uint256, uint256));
        return (fi == 1, fe == 1, pp);
    }

    function _o(uint256 price) internal pure returns (OracleState memory o) {
        o.price = price;
        o.lastMove = LastMove(0, 0, 0);
    }

    /// @dev Any input: on-chain == Python integer path, and poolPrice matches.
    function testFuzz_diff_matchesIntegerPath(uint256 fee, int256 delta, bool zeroForOne, uint160 s, uint256 price)
        public
    {
        fee = bound(fee, 1, 1_000_000);
        delta = bound(delta, -1_000, 2_000);
        price = bound(price, 0, uint256(type(uint128).max) + 1); // includes 0 and one past MAX_PRICE
        GapTrigger t = new GapTrigger(admin, fee, delta, 2e18);
        (bool fi,, uint256 pp) = _py(zeroForOne, s, price, fee, delta);
        assertEq(t.poolPrice(s), pp, "poolPrice");
        assertEq(t.multiplier(zeroForOne, 0, s, _o(price)) != WAD, fi, "flag vs integer path");
    }

    /// @dev Realistic prices (1 … 1e6 USDC/ETH, both sides): on-chain == exact rational definition.
    function testFuzz_diff_matchesExactDefinition(
        uint256 fee,
        int256 delta,
        bool zeroForOne,
        uint256 sqrtSeed,
        uint256 price
    ) public {
        fee = bound(fee, 1, 10_000);
        delta = bound(delta, -1_000, 2_000);
        price = bound(price, 1e18, 1e24);
        uint160 s = uint160(bound(sqrtSeed, uint256(1 << 96) / 1e6, uint256(1 << 96) / 1e3));
        GapTrigger t = new GapTrigger(admin, fee, delta, 2e18);
        (, bool fe,) = _py(zeroForOne, s, price, fee, delta);
        assertEq(t.multiplier(zeroForOne, 0, s, _o(price)) != WAD, fe, "flag vs exact definition");
    }
}
