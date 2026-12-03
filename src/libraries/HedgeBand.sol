// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {HedgeIntent, RISK_FLAG_HEDGE_NEEDED, RiskUpdate} from "../interfaces/CuratedTypes.sol";
import {IRiskEngine} from "../interfaces/IRiskEngine.sol";

/// @title HedgeBand — the hedge-band rule and the `HedgeIntent` both emitters build (ARCHITECTURE §4, §7, §10; C3)
/// @notice One perp position hedges the vault's Δ. gap = Δ_book + hedgePosition (signed; a short hedge is negative, so a
///         fully hedged book has gap 0). A hedge trade is needed when |gap| > band (strict).
///         WHO EMITS `ICuratedEvents.HedgeIntentRaised` (frozen interfaces):
///         - the hook (D4), after a swap, only when the RiskEngine's update has `RISK_FLAG_HEDGE_NEEDED`
///           (`fromUpdate`);
///         - the StrategyManager (E1–E4), after EVERY re-centre, pull and restore, inside the band or not
///           (`fromEngine`): Δ changes with the range, so the keeper always gets a fresh picture.
///         The RiskEngine only computes (it emits nothing). The intent is informational: the hedge keeper (G3) sizes
///         the trade (to −Δ_book) from it.
library HedgeBand {
    /// @notice |deltaBook + hedgePosition| > band.
    function isNeeded(int256 deltaBook, int256 hedgePosition, uint256 band) internal pure returns (bool) {
        return _abs(deltaBook + hedgePosition) > band;
    }

    /// @notice The intent for the given state.
    function build(int256 deltaBook, int256 hedgePosition, uint256 band, uint256 timestamp)
        internal
        pure
        returns (HedgeIntent memory)
    {
        return HedgeIntent({
            deltaBook: deltaBook,
            hedgePosition: hedgePosition,
            gap: deltaBook + hedgePosition,
            band: band,
            timestamp: timestamp
        });
    }

    /// @notice Hook side (afterSwap): the intent from the RiskEngine's `RiskUpdate`, stamped `block.timestamp`.
    ///         `needed` is the update's `RISK_FLAG_HEDGE_NEEDED` bit, which the RiskEngine sets with `isNeeded`.
    function fromUpdate(RiskUpdate memory update) internal view returns (bool needed, HedgeIntent memory intent) {
        needed = update.flags & RISK_FLAG_HEDGE_NEEDED != 0;
        intent = build(update.deltaBook, update.hedgePosition, update.band, block.timestamp);
    }

    /// @notice Strategy side (after a re-centre, pull or restore, once the new position is pushed with
    ///         `IRiskEngine.setPosition`): Δ_book at `sqrtPriceX96`, the reported hedge, and `IRiskEngine.hedgeBand()`,
    ///         stamped `block.timestamp`.
    /// @dev The band is `IRiskEngine.hedgeBand()`: the CURRENT pushed position valued at the LAST SWAP's pool price
    ///      (no interface change, no dependency on the concrete RiskEngine). So it follows a `setPosition` at once,
    ///      but at a price that may be older than `sqrtPriceX96`; after a pull (no liquidity) it is 0 and Δ_book is
    ///      the idle ETH. The intent is informational; the keeper sizes the trade.
    function fromEngine(IRiskEngine engine, uint160 sqrtPriceX96)
        internal
        view
        returns (bool needed, HedgeIntent memory intent)
    {
        int256 deltaBook = engine.deltaBookAt(sqrtPriceX96);
        int256 hedge = engine.riskState().hedgePosition;
        uint256 band = engine.hedgeBand();
        needed = isNeeded(deltaBook, hedge, band);
        intent = build(deltaBook, hedge, band, block.timestamp);
    }

    function _abs(int256 v) private pure returns (uint256) {
        // forge-lint: disable-next-line(unsafe-typecast) — sign checked; −type(int256).min reverts (checked math).
        return v < 0 ? uint256(-v) : uint256(v);
    }
}
