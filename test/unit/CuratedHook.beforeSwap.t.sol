// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapMath} from "@uniswap/v4-core/src/libraries/SwapMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {CuratedHook} from "../../src/CuratedHook.sol";
import {
    FEE_REASON_BASE,
    FEE_REASON_ORACLE_FAILED,
    FEE_REASON_ORACLE_STALE,
    FEE_REASON_SURCHARGED,
    FEE_REASON_SURCHARGE_PAUSED,
    FEE_REASON_TRIGGER_FAILED,
    HookConfig,
    LastMove,
    OracleState
} from "../../src/interfaces/CuratedTypes.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IToxicityTrigger} from "../../src/interfaces/IToxicityTrigger.sol";
import {Roles} from "../../src/interfaces/Roles.sol";
import {SafeCall} from "../../src/libraries/SafeCall.sol";

import {FailureModes} from "../mocks/FailureModes.sol";
import {CuratedHookFixtures} from "../utils/CuratedHookFixtures.sol";

/// @notice Shared checks for the D3 pricing tests: quoteFee before the swap, then the swap, then proof that exactly the
///         quoted fee was charged (fee growth on the input side = SwapMath fee at that fee; stored LP fee stays 0).
abstract contract BeforeSwapTestBase is CuratedHookFixtures {
    using StateLibrary for IPoolManager;

    uint256 internal constant NOW = 1_800_000_000;
    uint256 internal constant ETH_IN = 0.5 ether;
    uint256 internal constant USDC_IN = 1500e6;

    function _setUpPool() internal {
        vm.warp(NOW);
        deployAll();
        curatedHook.grantRole(Roles.GUARDIAN_ROLE, guardian);
    }

    /// @dev quoteFee == (fee, m, reason); the swap succeeds and is charged exactly `fee`.
    function _expectPricing(bool zeroForOne, uint24 fee, uint256 m, uint8 reason) internal {
        int256 amount = zeroForOne ? -int256(ETH_IN) : -int256(USDC_IN);
        (uint24 qFee, uint256 qM, uint8 qReason) = curatedHook.quoteFee(zeroForOne, amount);
        assertEq(qFee, fee, "quoted fee");
        assertEq(qM, m, "quoted multiplier");
        assertEq(qReason, reason, "quoted reason");
        _swapCharged(zeroForOne, amount, fee);
    }

    function _swapCharged(bool zeroForOne, int256 amount, uint24 fee) internal {
        (uint160 sqrtBefore,,,) = manager.getSlot0(poolId);
        uint128 liquidity = manager.getLiquidity(poolId);
        (uint256 fg0, uint256 fg1) = manager.getFeeGrowthGlobals(poolId);
        (,,, uint256 feeAmount) =
            SwapMath.computeSwapStep(sqrtBefore, zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT, liquidity, amount, fee);

        swap(zeroForOne ? alice : bob, zeroForOne, amount);

        (uint256 fg0After, uint256 fg1After) = manager.getFeeGrowthGlobals(poolId);
        (,,, uint24 storedFee) = manager.getSlot0(poolId);
        uint256 growth = zeroForOne ? fg0After - fg0 : fg1After - fg1;
        assertEq(growth, Math.mulDiv(feeAmount, 1 << 128, liquidity), "charged fee");
        assertEq(storedFee, 0, "override only");
    }

    function _oracleState() internal view returns (OracleState memory) {
        return oracle.read();
    }

    /// @dev Sweeps the swap's gas limit upward (1k steps) until the swap succeeds. Requires that some limit on the way
    ///      reverted with v4's WrappedError(hook, `callback`, SafeCall__InsufficientGas(gasLeft, requiredGas(cap)))
    ///      for one of `caps` (beforeSwap checks the oracle cap, then the trigger cap; afterSwap the riskGas cap)
    ///      (T22: too little gas to forward the full cap is the swapper's revert, not a fail-open), and that a larger
    ///      limit then succeeds. The caps are within the 120k margin (D5), so the window is found by search rather
    ///      than by a fixed gas limit.
    function _assertInsufficientGasThenOk(bytes4 callback, uint256 capA, uint256 capB) internal {
        SwapParams memory params =
            SwapParams({zeroForOne: true, amountSpecified: -int256(ETH_IN), sqrtPriceLimitX96: MIN_PRICE_LIMIT});
        PoolSwapTest.TestSettings memory settings =
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        bool seen;
        bool succeeded;
        for (uint256 g = 30_000; g <= 2_000_000; g += 1_000) {
            vm.prank(alice);
            try swapRouter.swap{value: ETH_IN, gas: g}(key, params, settings, "") {
                succeeded = true;
                break;
            } catch (bytes memory err) {
                if (err.length < 4 || bytes4(err) != CustomRevert.WrappedError.selector) continue;
                (address target, bytes4 sel, bytes memory reason,) =
                    abi.decode(_tail(err), (address, bytes4, bytes, bytes));
                if (
                    target != address(curatedHook) || sel != callback || reason.length < 4
                        || bytes4(reason) != SafeCall.SafeCall__InsufficientGas.selector
                ) continue;
                (uint256 left, uint256 required) = abi.decode(_tail(reason), (uint256, uint256));
                assertTrue(
                    required == capA * 64 / 63 + 5000 || required == capB * 64 / 63 + 5000,
                    "requiredGas(one of the caps)"
                );
                assertLt(left, required);
                seen = true;
            }
        }
        assertTrue(seen, "no SafeCall__InsufficientGas from this callback");
        assertTrue(succeeded, "the swap never succeeded");
    }

    function _tail(bytes memory b) internal pure returns (bytes memory out) {
        out = new bytes(b.length - 4);
        for (uint256 i; i < out.length; ++i) {
            out[i] = b[i + 4];
        }
    }
}

/// @notice D3: fail-open pricing in beforeSwap (ARCHITECTURE §5) with the oracle and trigger mocks.
contract CuratedHookBeforeSwapTest is BeforeSwapTestBase {
    function setUp() public {
        _setUpPool();
    }

    // ================================================================== normal and surcharged

    function test_normal_baseFee() public {
        _expectPricing(true, 3000, 1e18, FEE_REASON_BASE);
        _expectPricing(false, 3000, 1e18, FEE_REASON_BASE);
    }

    /// @notice Surcharge only in the trigger's direction: the other direction pays the base fee (both orientations).
    function test_surcharged_bothDirections() public {
        mockTrigger.setMultiplier(2e18);
        mockTrigger.setDirectionFilter(1); // ETH sells (after a down-move)
        _expectPricing(true, 6000, 2e18, FEE_REASON_SURCHARGED);
        _expectPricing(false, 3000, 1e18, FEE_REASON_BASE);

        mockTrigger.setDirectionFilter(2); // ETH buys (after an up-move)
        _expectPricing(false, 6000, 2e18, FEE_REASON_SURCHARGED);
        _expectPricing(true, 3000, 1e18, FEE_REASON_BASE);
    }

    /// @notice m is capped at maxMultiplierWad first; the guardian's lower cap applies at once.
    function test_multiplier_capped() public {
        mockTrigger.setMultiplier(5e18);
        _expectPricing(true, 6000, 2e18, FEE_REASON_SURCHARGED);
        vm.prank(guardian);
        curatedHook.setMaxMultiplier(1.5e18);
        _expectPricing(true, 4500, 1.5e18, FEE_REASON_SURCHARGED);
    }

    /// @notice A discount (m < 1x) is clamped at minFee and is not a surcharge.
    function test_discount_clampedAtMinFee() public {
        mockTrigger.setMultiplier(0.9e18);
        _expectPricing(true, 2700, 0.9e18, FEE_REASON_BASE);
        mockTrigger.setMultiplier(0.5e18);
        _expectPricing(true, 2400, 0.5e18, FEE_REASON_BASE);
    }

    function test_surcharge_clampedAtMaxFee() public {
        HookConfig memory c = defaultHookConfig();
        c.maxFee = 5000;
        curatedHook.setConfig(c);
        mockTrigger.setMultiplier(2e18);
        _expectPricing(true, 5000, 2e18, FEE_REASON_SURCHARGED);
    }

    /// @notice The trigger receives the swap's direction and amount, the pre-swap pool price and the oracle state.
    function test_trigger_receivesSwapAndOracleArgs() public {
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(manager, poolId);
        OracleState memory o = _oracleState();
        vm.expectCall(
            address(mockTrigger), abi.encodeCall(IToxicityTrigger.multiplier, (true, -int256(ETH_IN), sqrtP, o))
        );
        swap(alice, true, -int256(ETH_IN));
    }

    // ================================================================== oracle staleness and validity

    /// @notice age = maxOracleAge (360 s) still prices; 361 s → base fee, ORACLE_STALE.
    function test_staleOracle_boundary() public {
        mockTrigger.setMultiplier(2e18);
        setOraclePriceAt(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)), NOW - 360);
        _expectPricing(true, 6000, 2e18, FEE_REASON_SURCHARGED);
        setOraclePriceAt(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)), NOW - 361);
        _expectPricing(true, 3000, 1e18, FEE_REASON_ORACLE_STALE);
    }

    /// @notice ts = now + 5 (MAX_ORACLE_FUTURE_DRIFT) is valid with age 0; now + 6 is ORACLE_FAILED.
    function test_futureTimestamp_boundary() public {
        assertEq(curatedHook.MAX_ORACLE_FUTURE_DRIFT(), 5);
        mockTrigger.setMultiplier(2e18);
        uint256 price = sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK));
        setOraclePriceAt(price, NOW + 5);
        _expectPricing(true, 6000, 2e18, FEE_REASON_SURCHARGED);
        setOraclePriceAt(price, NOW + 6);
        _expectPricing(true, 3000, 1e18, FEE_REASON_ORACLE_FAILED);
    }

    /// @notice Every invalid decoded value fails open: price 0, timestamp 0, sqrtPriceX96 0 / below MIN / at MAX,
    ///         direction outside {-1, 0, 1}.
    function test_invalidOracleValues_failOpen() public {
        mockTrigger.setMultiplier(2e18);
        OracleState memory good = _oracleState();
        OracleState[7] memory bad;
        for (uint256 i; i < bad.length; ++i) {
            bad[i] = _oracleState(); // a fresh copy each: memory structs assign by reference
        }
        bad[0].price = 0;
        bad[1].timestamp = 0;
        bad[2].sqrtPriceX96 = 0;
        bad[3].sqrtPriceX96 = TickMath.MIN_SQRT_PRICE - 1;
        bad[4].sqrtPriceX96 = TickMath.MAX_SQRT_PRICE;
        bad[5].lastMove = LastMove({timestamp: NOW, direction: 2, sizeBps: 6});
        bad[6].lastMove = LastMove({timestamp: NOW, direction: -2, sizeBps: 6});
        for (uint256 i; i < bad.length; ++i) {
            oracle.setState(bad[i]);
            _expectPricing(true, 3000, 1e18, FEE_REASON_ORACLE_FAILED);
        }
        oracle.setState(good);
        _expectPricing(true, 6000, 2e18, FEE_REASON_SURCHARGED);
    }

    // ================================================================== failure modes

    /// @notice Every FailureModes mode on the oracle → base fee, ORACLE_FAILED; the swap succeeds.
    function test_oracleFailureModes_failOpen() public {
        mockTrigger.setMultiplier(2e18);
        for (uint8 i = 1; i <= uint8(type(FailureModes.Mode).max); ++i) {
            oracle.setMode(FailureModes.Mode(i));
            _expectPricing(true, 3000, 1e18, FEE_REASON_ORACLE_FAILED);
        }
    }

    /// @notice Every FailureModes mode on the trigger → base fee, TRIGGER_FAILED; the swap succeeds.
    function test_triggerFailureModes_failOpen() public {
        mockTrigger.setMultiplier(2e18);
        for (uint8 i = 1; i <= uint8(type(FailureModes.Mode).max); ++i) {
            mockTrigger.setMode(FailureModes.Mode(i));
            _expectPricing(true, 3000, 1e18, FEE_REASON_TRIGGER_FAILED);
        }
    }

    /// @notice The setters refuse an address without code (D5), but a target can still lose its code later; such a
    ///         call-out returns no data and fails open (simulated by etching the code away).
    function test_noCodeOracle_failOpen() public {
        vm.etch(address(oracle), "");
        _expectPricing(true, 3000, 1e18, FEE_REASON_ORACLE_FAILED);
    }

    function test_noCodeTrigger_failOpen() public {
        vm.etch(address(mockTrigger), "");
        _expectPricing(true, 3000, 1e18, FEE_REASON_TRIGGER_FAILED);
    }

    // ================================================================== surcharge paused

    function test_paused_baseFee_noTriggerCall() public {
        mockTrigger.setMultiplier(2e18);
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        _expectPricing(true, 3000, 1e18, FEE_REASON_SURCHARGE_PAUSED);
    }

    /// @notice Owner requirement: paused + oracle failed → base fee, reason SURCHARGE_PAUSED, swap succeeds.
    function test_paused_oracleFailed_reasonPaused() public {
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        oracle.setMode(FailureModes.Mode.Revert);
        _expectPricing(true, 3000, 1e18, FEE_REASON_SURCHARGE_PAUSED);
    }

    function test_paused_oracleStale_reasonPaused() public {
        vm.prank(guardian);
        curatedHook.setSurchargePaused(true);
        setOraclePriceAt(sqrtPriceX96ToPrice(TickMath.getSqrtPriceAtTick(START_TICK)), NOW - 1000);
        _expectPricing(true, 3000, 1e18, FEE_REASON_SURCHARGE_PAUSED);
    }

    // ================================================================== gas starvation (T22)

    /// @notice A swap sent with too little gas to forward the oracle cap reverts SafeCall__InsufficientGas (wrapped by
    ///         v4 as a beforeSwap failure, required = requiredGas(oracleGas) or requiredGas(triggerGas)); with enough
    ///         gas the same swap succeeds.
    function test_insufficientGas_reverts() public {
        HookConfig memory c = curatedHook.config();
        _assertInsufficientGasThenOk(IHooks.beforeSwap.selector, c.oracleGas, c.triggerGas);
    }
}
