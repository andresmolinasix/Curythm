// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";

import {LPMath} from "../src/libraries/LPMath.sol";

/// @notice C1 follow-up: LPMath rounding direction against an exact reference (Python `Decimal`, 80 digits) through
///         `vm.ffi`. `diff` profile only: `FOUNDRY_PROFILE=diff forge test`.
contract LPMathRoundingTest is Test {
    string internal python;

    function setUp() public {
        python = vm.envOr("PYTHON", string("python3"));
    }

    /// @dev liquidityFromValue sizes deposits, so it must never exceed ⌊exact L⌋. Its denominator D (recomputed here
    ///      as in LPMath) exceeds the exact one by < 5 wei (2⌈√P⌉ < 2, ⌊√Pa⌋ < 1, ⌊P/⌈√Pb⌉⌋ < 1 + P/Pb), so the
    ///      shortfall is < L · 5 / D + 1 wei.
    function testFuzz_liquidityFromValue_roundsDown(uint256 v, uint256 pa, uint256 widthBps, uint256 p) public {
        pa = bound(pa, 100e18, 100_000e18);
        uint256 pb = pa + pa * bound(widthBps, 1, 100_000) / 10_000;
        p = bound(p, pa + 1, pb - 1);
        v = bound(v, 1e18, 1e30);

        string[] memory cmd = new string[](8);
        (cmd[0], cmd[1], cmd[2], cmd[3]) = (python, "-I", "test/reference/lp_math_ffi.py", "liquidity_exact");
        (cmd[4], cmd[5], cmd[6], cmd[7]) = (vm.toString(v), vm.toString(p), vm.toString(pa), vm.toString(pb));
        uint256 exactFloor = abi.decode(vm.ffi(cmd), (uint256));

        uint256 l = LPMath.liquidityFromValue(v, p, pa, pb);
        assertLe(l, exactFloor, "rounds down");
        uint256 d = 2 * Math.sqrt(p * 1e18, Math.Rounding.Ceil)
            - (Math.sqrt(pa * 1e18) + Math.mulDiv(p, 1e18, Math.sqrt(pb * 1e18, Math.Rounding.Ceil)));
        assertGe(l + Math.mulDiv(exactFloor, 5, d) + 1, exactFloor, "short by < L * 5 / D");
    }
}
