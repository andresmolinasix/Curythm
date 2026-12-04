// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {WAD} from "../interfaces/CuratedTypes.sol";
import {LPMath} from "./LPMath.sol";

/// @title StrategyMath — StrategyManager's pure range, sizing, NAV and deviation math
/// @notice An external library (public functions, linked and deployed separately) so StrategyManager stays under the
///         EIP-170 runtime size limit. Pure functions only: callers pass every input, so a library call can't read or
///         write StrategyManager storage. Each function is the code that was inline in StrategyManager, unchanged.
library StrategyMath {
    using SafeCast for uint256;

    uint256 internal constant BPS = 10_000;
    /// @dev wei × (USDC per ETH, 1e18) / 1e30 = USDC (1e6).
    uint256 internal constant ETH_VALUE_DIVISOR = 1e30;
    /// @dev Reference liquidity for the ETH/USDC value split of a range (any large L gives the same ratio).
    uint128 internal constant SPLIT_REF_LIQUIDITY = 1e24;

    /// @notice The swap that brings `eth`/`usdcAmt` to the ETH/USDC value split of [tickLower, tickUpper] at the
    ///         oracle price. `ethForUsdc` is the direction, `swapIn` the input (0: no swap), and `minOut` =
    ///         max(`minAmountOutFloor`, oracle value of `swapIn` × (1 − `maxSlippageBps`)).
    function rebalanceSwap(
        uint160 sqrtPriceX96,
        uint256 price,
        int24 tickLower,
        int24 tickUpper,
        uint256 eth,
        uint256 usdcAmt,
        uint256 maxSlippageBps,
        uint256 minAmountOutFloor
    ) public pure returns (bool ethForUsdc, uint256 swapIn, uint256 minOut) {
        (uint256 x1, uint256 y1) = LPMath.amountsRaw(sqrtPriceX96, tickLower, tickUpper, SPLIT_REF_LIQUIDITY);
        uint256 vx = Math.mulDiv(x1, price, ETH_VALUE_DIVISOR);
        uint256 ethValue = Math.mulDiv(eth, price, ETH_VALUE_DIVISOR);
        uint256 targetEthValue = Math.mulDiv(ethValue + usdcAmt, vx, vx + y1);
        uint256 slip = BPS - maxSlippageBps;
        if (ethValue > targetEthValue) {
            ethForUsdc = true;
            swapIn = Math.mulDiv(ethValue - targetEthValue, ETH_VALUE_DIVISOR, price);
            if (swapIn == 0) return (false, 0, 0);
            minOut = Math.max(minAmountOutFloor, Math.mulDiv(swapIn, price * slip, ETH_VALUE_DIVISOR * BPS));
        } else if (targetEthValue > ethValue) {
            // ≥ 1 here, and ≤ usdcAmt: targetEthValue = ⌊(ethValue + usdcAmt)·vx/(vx + y1)⌋ ≤ ethValue + usdcAmt.
            swapIn = targetEthValue - ethValue;
            minOut = Math.max(minAmountOutFloor, Math.mulDiv(swapIn, ETH_VALUE_DIVISOR * slip, price * BPS));
        }
    }

    /// @notice Largest L that `eth`/`usdcAmt` (less 1 wei each, for the pool's round-up) fund on the range at `sqrtP`.
    function liquidityFor(uint160 sqrtP, int24 tickLower, int24 tickUpper, uint256 eth, uint256 usdcAmt)
        public
        pure
        returns (uint128)
    {
        return LiquidityAmounts.getLiquidityForAmounts(
            sqrtP,
            TickMath.getSqrtPriceAtTick(tickLower),
            TickMath.getSqrtPriceAtTick(tickUpper),
            eth > 0 ? eth - 1 : 0,
            usdcAmt > 0 ? usdcAmt - 1 : 0
        );
    }

    /// @notice [floor(tick(P·(1 − widthBelow))), ceil(tick(P·(1 + widthAbove)))] at `sqrtP`, aligned to
    ///         `tickSpacing`. √ factors are WAD; the band is at least as wide as configured.
    function targetRangeAt(uint256 sqrtP, uint256 widthBelowBps, uint256 widthAboveBps, int24 tickSpacing)
        public
        pure
        returns (int24 tickLower, int24 tickUpper)
    {
        uint256 lowerF = Math.sqrt((BPS - widthBelowBps) * 1e32); // √(1 − w) × 1e18
        uint256 upperF = Math.sqrt((BPS + widthAboveBps) * 1e32, Math.Rounding.Ceil);
        uint160 sLower = Math.mulDiv(sqrtP, lowerF, WAD).toUint160();
        uint160 sUpper = Math.mulDiv(sqrtP, upperF, WAD, Math.Rounding.Ceil).toUint160();
        int24 tl = TickMath.getTickAtSqrtPrice(sLower);
        int24 tu = TickMath.getTickAtSqrtPrice(sUpper);
        if (TickMath.getSqrtPriceAtTick(tu) < sUpper) ++tu;
        tickLower = _floorTick(tl, tickSpacing);
        tickUpper = -_floorTick(-tu, tickSpacing);
    }

    /// @notice Whether `sqrtP` is at or outside [tickLower, tickUpper] (the re-centre trigger, reason 1).
    function outOfBand(uint256 sqrtP, int24 tickLower, int24 tickUpper) public pure returns (bool) {
        return sqrtP <= TickMath.getSqrtPriceAtTick(tickLower) || sqrtP >= TickMath.getSqrtPriceAtTick(tickUpper);
    }

    /// @notice Whether `sqrtP` is in the edge zone of [tickLower, tickUpper]: P ≤ P_lower·(1 + b) or
    ///         P ≥ P_upper·(1 − b), with b = `edgeBufferBps`. b = 0 → never. Meant for a price inside the band
    ///         (`outOfBand` is checked first); √ factors are WAD, rounded so the zone is never wider than b.
    function inEdgeZone(uint256 sqrtP, int24 tickLower, int24 tickUpper, uint256 edgeBufferBps)
        public
        pure
        returns (bool)
    {
        if (edgeBufferBps == 0) return false;
        uint256 lowerEdge =
            Math.mulDiv(TickMath.getSqrtPriceAtTick(tickLower), Math.sqrt((BPS + edgeBufferBps) * 1e32), WAD);
        uint256 upperEdge = Math.mulDiv(
            TickMath.getSqrtPriceAtTick(tickUpper),
            Math.sqrt((BPS - edgeBufferBps) * 1e32, Math.Rounding.Ceil),
            WAD,
            Math.Rounding.Ceil
        );
        return sqrtP <= lowerEdge || sqrtP >= upperEdge;
    }

    /// @notice Position value in USDC (1e6), rounded down: principal from `LPMath.amountsRaw` at `sqrtPriceX96` plus
    ///         the uncollected fees, ETH valued at `price` (USDC per ETH, 1e18).
    function positionValue(
        uint256 price,
        uint160 sqrtPriceX96,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 fees0,
        uint256 fees1
    ) public pure returns (uint256) {
        (uint256 amount0, uint256 amount1) = LPMath.amountsRaw(sqrtPriceX96, tickLower, tickUpper, liquidity);
        return Math.mulDiv(amount0 + fees0, price, ETH_VALUE_DIVISOR) + amount1 + fees1;
    }

    /// @notice |(sp/so)² − 1| in bps, rounded up, overflow-free (saturates at max for a ratio ≥ 1e18). s = |sp − so|/so
    ///         (WAD, up); (sp/so)² − 1 = s(2 + s) above, 1 − (sp/so)² = s(2 − s) below. An uninitialized pool
    ///         (sp = 0) gives 10,000 bps. Same formula as the hook's POOL_ORACLE_DEVIATION alert.
    function deviationBps(uint160 sqrtPool, uint256 sqrtOracle) public pure returns (uint256) {
        uint256 sp = sqrtPool;
        uint256 s =
            Math.mulDiv(sp > sqrtOracle ? sp - sqrtOracle : sqrtOracle - sp, WAD, sqrtOracle, Math.Rounding.Ceil);
        uint256 devWad;
        if (sp >= sqrtOracle) {
            if (s >= 1e36) return type(uint256).max;
            devWad = Math.mulDiv(s, 2 * WAD + s, WAD, Math.Rounding.Ceil);
        } else {
            devWad = Math.mulDiv(s, 2 * WAD - s, WAD, Math.Rounding.Ceil);
        }
        return Math.ceilDiv(devWad, 1e14);
    }

    function _floorTick(int24 t, int24 tickSpacing) private pure returns (int24) {
        int24 r = t % tickSpacing;
        return r < 0 ? t - r - tickSpacing : t - r;
    }
}
