// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {RiskEngine} from "../../src/RiskEngine.sol";
import {FEE_REASON_SURCHARGED, HookConfig, Position, SwapRecord} from "../../src/interfaces/CuratedTypes.sol";
import {ICuratedHook} from "../../src/interfaces/ICuratedHook.sol";
import {GasBudget} from "../utils/GasBudget.sol";
import {CallOutGasBase} from "./CallOutGas.t.sol";

/// @notice C2 gas acceptance: `recordSwap` ≤ 38k in-cap and ≤ 40k caller-side, cold, worst case (ARCHITECTURE §12).
/// @dev The meter contract is the bound hook. Worst case: in-range position (two SqrtPriceMath amounts, both
///      roundings), ETH-in fee valued at the oracle price, flagged, oracle alert, hedge needed.
contract RiskEngineGasTest is CallOutGasBase {
    int24 internal constant TL = -198_060; // ≈ 2,500 USDC/ETH
    int24 internal constant TU = -194_700; // ≈ 3,500 USDC/ETH
    int24 internal constant T_SWAP = -196_000; // ≈ 3,078 USDC/ETH

    RiskEngine internal engine;
    address internal strategy = makeAddr("strategy");
    address internal reporter = makeAddr("reporter");

    function setUp() public override {
        super.setUp();
        engine = new RiskEngine(address(this), 0.5e18, 330);
        // The bound hook must expose config().maxOracleAge > oracleAlertAge (bind checks it); stub it here.
        HookConfig memory hc;
        hc.maxOracleAge = 360;
        vm.mockCall(address(meter), abi.encodeCall(ICuratedHook.config, ()), abi.encode(hc));
        engine.bind(address(meter), strategy, reporter);
        vm.prank(strategy);
        engine.setPosition(Position(TL, TU, 1e18, bytes32(0)), 1e18);
        vm.prank(reporter);
        engine.setHedgePosition(-1e18);
    }

    function _oracle() internal pure override returns (address) {
        return address(0);
    }

    function _trigger() internal pure override returns (address) {
        return address(0);
    }

    function _risk() internal view override returns (address) {
        return address(engine);
    }

    function _swapRecord() internal pure override returns (SwapRecord memory r) {
        r = SwapRecord({
            zeroForOne: true,
            amount0: -1e18,
            amount1: 3000e6,
            feePips: 6000,
            multiplierWad: 2e18,
            flagged: true,
            oraclePrice: 3080e18,
            oracleAge: 331,
            sqrtPriceX96After: TickMath.getSqrtPriceAtTick(T_SWAP),
            tickAfter: T_SWAP,
            feeReason: FEE_REASON_SURCHARGED
        });
    }

    /// @dev Steady state: one swap already recorded at a different price, so every slot holds non-sentinel values and
    ///      the measured swap changes every written slot (no no-op SSTOREs).
    function _prepareWorstCase() internal override {
        SwapRecord memory r = _swapRecord();
        r.tickAfter = T_SWAP + 100;
        r.sqrtPriceX96After = TickMath.getSqrtPriceAtTick(T_SWAP + 100);
        vm.prank(address(meter));
        engine.recordSwap(r);
    }

    /// @notice First swap after bind: the sentinels keep it within the same budget (no zero → non-zero writes).
    function test_gas_afterSwap_recordSwapFirstAfterBind() public {
        uint256 used = _measureRisk(address(engine));
        uint256 inCap = _inCap(used, _measureRisk(address(trivial192)));
        emit log_named_uint("recordSwap first swap, caller-side", used);
        emit log_named_uint("recordSwap first swap, in-cap", inCap);
        assertLe(used, GasBudget.MAX_RECORD_SWAP, "first recordSwap over 40k");
        assertLe(inCap, GasBudget.RECORD_SWAP_BUDGET, "first recordSwap over 38k in-cap");
    }

    /// @notice Same numbers for the steady-state case, logged for the report.
    function test_gas_afterSwap_recordSwapLog() public {
        _prepareWorstCase();
        uint256 used = _measureRisk(address(engine));
        uint256 inCap = _inCap(used, _measureRisk(address(trivial192)));
        emit log_named_uint("recordSwap steady state, caller-side", used);
        emit log_named_uint("recordSwap steady state, in-cap", inCap);
    }
}
