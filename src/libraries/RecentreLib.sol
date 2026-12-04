// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {HedgeIntent, OracleState, Position} from "../interfaces/CuratedTypes.sol";
import {ICuratedEvents} from "../interfaces/ICuratedEvents.sol";
import {ICuratedHook} from "../interfaces/ICuratedHook.sol";
import {IRiskEngine} from "../interfaces/IRiskEngine.sol";
import {IStrategyManager} from "../interfaces/IStrategyManager.sol";
import {ISwapAdapter} from "../interfaces/ISwapAdapter.sol";
import {StrategyMath} from "./StrategyMath.sol";
import {StrategyState} from "./StrategyState.sol";

/// @title RecentreLib — StrategyManager's RangePolicy: re-centre trigger, edge dwell, external rebalance swap (E2)
/// @notice An external library (design/changes/E2-size.md, option A). Its public functions take the StrategyManager's
///         `StrategyState storage` and run by DELEGATECALL in the StrategyManager's context: `address(this)`, the
///         balances, the adapter approvals and the events are the StrategyManager's. Role checks, the oracle checks,
///         the liquidity path and NAV stay in StrategyManager; callers pass the checked oracle state in.
library RecentreLib {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;

    /// @notice `shouldRecentre` reasons (IStrategyManager): none, out of band, edge dwell elapsed.
    uint8 internal constant REASON_NONE = 0;
    uint8 internal constant REASON_OUT_OF_BAND = 1;
    uint8 internal constant REASON_EDGE_DWELL = 2;

    uint256 internal constant BPS = 10_000;
    uint256 internal constant ETH_VALUE_DIVISOR = 1e30;

    // Same names and selectors as StrategyManager's contract-local errors.
    error StrategyManager__SwapAdapterNotSet();
    error StrategyManager__InsufficientIdleEth(uint256 requested, uint256 available);

    /// @notice Whether the RangePolicy wants a re-centre at oracle `sqrtP`, and why.
    /// @dev No active position → (false, 0) (the first deployment is E7's `deployIdle`). Reason 1: `sqrtP` at or
    ///      outside the active band. Reason 2: `sqrtP` in the edge zone (within `edgeBufferBps` of an edge) and the
    ///      dwell timer (`pokeEdge`) started ≥ `edgeDwell` ago; with `edgeDwell` = 0, as soon as it is in the zone.
    function shouldRecentre(StrategyState storage s, uint256 sqrtP) public view returns (bool, uint8) {
        Position memory p = s.position;
        if (p.liquidity == 0) return (false, REASON_NONE);
        if (StrategyMath.outOfBand(sqrtP, p.tickLower, p.tickUpper)) return (true, REASON_OUT_OF_BAND);
        if (!StrategyMath.inEdgeZone(sqrtP, p.tickLower, p.tickUpper, s.rangeConfig.edgeBufferBps)) {
            return (false, REASON_NONE);
        }
        uint256 dwell = s.rangeConfig.edgeDwell;
        uint256 since = s.edgeSince;
        // forge-lint: disable-next-line(block-timestamp) — dwell in seconds (T_edge ≥ minutes); no exactness needed.
        if (dwell == 0 || (since != 0 && block.timestamp >= since + dwell)) return (true, REASON_EDGE_DWELL);
        return (false, REASON_NONE);
    }

    /// @notice Starts the edge-dwell timer when oracle `sqrtP` is in the edge zone (or out of band) and no timer runs;
    ///         clears it when the price is back in the band's interior. State only; emits `EdgeDwellStarted` /
    ///         `EdgeDwellCleared` with the oracle tick.
    function pokeEdge(StrategyState storage s, uint256 sqrtP) public {
        Position memory p = s.position;
        bool zone = p.liquidity != 0
            && (StrategyMath.outOfBand(sqrtP, p.tickLower, p.tickUpper)
                || StrategyMath.inEdgeZone(sqrtP, p.tickLower, p.tickUpper, s.rangeConfig.edgeBufferBps));
        uint64 since = s.edgeSince;
        if (zone && since == 0) {
            // forge-lint: disable-next-line(unsafe-typecast) — block.timestamp fits uint64.
            s.edgeSince = uint64(block.timestamp);
            // forge-lint: disable-next-line(reentrancy-events) — no external call here (pure StrategyMath only).
            emit IStrategyManager.EdgeDwellStarted(_tick(sqrtP), block.timestamp);
        } else if (!zone && since != 0) {
            s.edgeSince = 0;
            // forge-lint: disable-next-line(reentrancy-events) — no external call here (pure StrategyMath only).
            emit IStrategyManager.EdgeDwellCleared(_tick(sqrtP));
        }
    }

    /// @notice Clears a running edge-dwell timer (after a re-centre: the timer belonged to the old band).
    function resetEdge(StrategyState storage s, uint256 sqrtP) public {
        if (s.edgeSince != 0) {
            s.edgeSince = 0;
            // forge-lint: disable-next-line(reentrancy-events) — no external call before it in this function.
            emit IStrategyManager.EdgeDwellCleared(_tick(sqrtP));
        }
    }

    /// @notice Swaps through the swap adapter so `eth`/`usdcAmt` match the ETH/USDC value split of [tickLower,
    ///         tickUpper] at the oracle price. Output measured by balance difference (never the adapter's return
    ///         value); min out = max(`minAmountOutFloor`, oracle value × (1 − `maxSlippageBps`)), else
    ///         `StrategyManager__SlippageExceeded`. Approval reset to 0 after a USDC swap. Updates idle balances.
    /// @return swapIn Amount sold (ETH wei or USDC 1e6; 0 when no swap).
    /// @return swapOut Amount bought.
    /// @return ethAfter `eth` after the swap.
    /// @return usdcAfter `usdcAmt` after the swap.
    function rebalance(
        StrategyState storage s,
        IERC20 usdc,
        OracleState memory o,
        int24 tickLower,
        int24 tickUpper,
        uint256 eth,
        uint256 usdcAmt,
        uint256 minAmountOutFloor,
        bytes calldata swapData
    ) public returns (uint256 swapIn, uint256 swapOut, uint256 ethAfter, uint256 usdcAfter) {
        bool ethForUsdc;
        uint256 minOut;
        (ethForUsdc, swapIn, minOut) = StrategyMath.rebalanceSwap(
            o.sqrtPriceX96.toUint160(),
            o.price,
            tickLower,
            tickUpper,
            eth,
            usdcAmt,
            s.rangeConfig.maxSlippageBps,
            minAmountOutFloor
        );
        (ethAfter, usdcAfter) = (eth, usdcAmt);
        if (swapIn == 0) return (0, 0, ethAfter, usdcAfter);
        if (ethForUsdc) {
            swapOut = _swapEthForUsdc(s, usdc, swapIn, minOut, swapData);
            (ethAfter, usdcAfter) = (eth - swapIn, usdcAmt + swapOut);
        } else {
            swapOut = _swapUsdcForEth(s, usdc, swapIn, minOut, swapData);
            (ethAfter, usdcAfter) = (eth + swapOut, usdcAmt - swapIn);
        }
    }

    /// @notice Emits `HedgeIntentRaised` from the RiskEngine's view at oracle `sqrtP` (after every re-centre, pull and
    ///         restore; ARCHITECTURE §7 hedge coupling). gap = deltaBook + hedgePosition; the RiskEngine and the
    ///         hedge keeper decide whether to act. No RiskEngine on the hook (unbound) → nothing to report.
    function raiseHedgeIntent(ICuratedHook hook, uint160 sqrtP) public {
        IRiskEngine risk = hook.riskEngine();
        if (address(risk) == address(0)) return;
        int256 deltaBook = risk.deltaBookAt(sqrtP);
        int256 hedge = risk.riskState().hedgePosition;
        // forge-lint: disable-next-item(reentrancy-events) — reads from the RiskEngine (views) feed the event itself.
        emit ICuratedEvents.HedgeIntentRaised(HedgeIntent({
                deltaBook: deltaBook,
                hedgePosition: hedge,
                gap: deltaBook + hedge,
                band: risk.hedgeBand(),
                timestamp: block.timestamp
            }));
    }

    // ------------------------------------------------------------------ private

    // The adapter is untrusted, so the output is the USDC balance difference around the call. Re-entry can't move that
    // balance into the measurement: recentre (the caller), onDeposit and payWithdrawal share one nonReentrant lock,
    // and unlockCallback only runs inside an unlock this contract started (`_unlocking` is false during the swap).
    // The adapter itself can only add USDC (its own funds), never take any; minOut is checked on the difference.
    // slither-disable-start reentrancy-balance
    function _swapEthForUsdc(StrategyState storage s, IERC20 usdc, uint256 amountIn, uint256 minOut, bytes calldata d)
        private
        returns (uint256 out)
    {
        ISwapAdapter adapter = s.swapAdapter;
        if (address(adapter) == address(0)) revert StrategyManager__SwapAdapterNotSet();
        uint256 idle = s.idleEth;
        if (amountIn > idle) revert StrategyManager__InsufficientIdleEth(amountIn, idle);
        uint256 before = usdc.balanceOf(address(this));
        s.idleEth = idle - amountIn;
        // forge-lint: disable-next-line(unused-return) — output measured by balance difference, not the return value.
        adapter.swap{value: amountIn}(address(0), address(usdc), amountIn, minOut, d);
        out = usdc.balanceOf(address(this)) - before;
        if (out < minOut) revert IStrategyManager.StrategyManager__SlippageExceeded(out, minOut);
        s.idleUsdc += out;
    }
    // slither-disable-end reentrancy-balance

    function _swapUsdcForEth(StrategyState storage s, IERC20 usdc, uint256 amountIn, uint256 minOut, bytes calldata d)
        private
        returns (uint256 out)
    {
        ISwapAdapter adapter = s.swapAdapter;
        if (address(adapter) == address(0)) revert StrategyManager__SwapAdapterNotSet();
        uint256 idle = s.idleUsdc;
        if (amountIn > idle) revert IStrategyManager.StrategyManager__InsufficientIdleUsdc(amountIn, idle);
        uint256 before = address(this).balance;
        s.idleUsdc = idle - amountIn;
        usdc.forceApprove(address(adapter), amountIn);
        // Output measured by balance difference (not the return value), under the caller's nonReentrant.
        // forge-lint: disable-next-line(unused-return, reentrancy-balance)
        adapter.swap(address(usdc), address(0), amountIn, minOut, d);
        usdc.forceApprove(address(adapter), 0);
        out = address(this).balance - before;
        if (out < minOut) revert IStrategyManager.StrategyManager__SlippageExceeded(out, minOut);
        s.idleEth += out;
    }

    function _tick(uint256 sqrtP) private pure returns (int24) {
        return TickMath.getTickAtSqrtPrice(sqrtP.toUint160());
    }
}
