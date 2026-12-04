/**
 * Fixture data for screen 5 (hedge) until the stack is deployed (C1/C2).
 *
 * Follows ARCHITECTURE §7, §9, §10 and the frozen interfaces:
 * - Δ_book = the LP position's ETH + idle ETH, recomputed by the RiskEngine on every swap (afterSwap);
 * - gap = Δ_book + hedgePosition (HedgeIntent.gap); the hook emits HedgeIntentRaised while |gap| > band;
 * - band = bandEthPer10k × capital / 10,000 USDC (IRiskEngine.hedgeBand, default 0.5 ETH per $10K);
 * - the hedge keeper trades on the venue, then posts a signed report (HedgeReported); the reporter pushes the
 *   position to the RiskEngine (HedgePositionSet). Reports also refresh equity on a schedule;
 * - hedge equity (margin + unrealized P&L) enters NAV (NavBreakdown.hedgeEquity); margin is vault capital on
 *   the venue, there is no separate reserve in v1.
 *
 * Demo-sized: a 10,000 USDC deposit, 7,500 in the range (−4.6% / +4.3%), 1,500 idle, 1,000 sent to the venue.
 */

import { createSimStore, gaussian, poisson, type Rng } from "./sim-store";

export interface HedgeParams {
  bandEthPer10k: number; // ETH per 10,000 USDC of capital
  widthBelowBps: number;
  widthAboveBps: number;
  reportEveryS: number; // scheduled equity refresh (keeper)
  maxReportAge: number; // s; hedgeEquity() reverts past this (fixture value, set at deploy)
  keeperDelayS: [number, number]; // intent → report
  fundingPerSecond: number; // fraction of notional
}

export const HEDGE_PARAMS: HedgeParams = {
  bandEthPer10k: 0.5,
  widthBelowBps: 460,
  widthAboveBps: 430,
  reportEveryS: 120,
  maxReportAge: 600,
  keeperDelayS: [5, 12],
  fundingPerSecond: 0.0001 / 3600, // 0.01% per hour
};

/** IHedgeReporter.latest(), amounts in ETH / USDC. */
export interface HedgeReport {
  position: number; // ETH, negative = short
  equityUsdc: number;
  marginBalanceUsdc: number;
  fundingPaidUsdc: number;
  cumulativeDepositsUsdc: number;
  cumulativeWithdrawalsUsdc: number;
  timestamp: number;
  nonce: number;
}

export interface NavBreakdown {
  positionValue: number;
  idleUsdc: number;
  idleEthValue: number;
  hedgeEquity: number;
  marginInTransit: number;
  accruedCosts: number;
  total: number;
}

export type HedgeEvent =
  | { kind: "intent"; id: number; t: number; deltaBook: number; hedgePosition: number; gap: number; band: number; swaps: number }
  | { kind: "reported"; id: number; t: number; position: number; equityUsdc: number; nonce: number; rebalance: boolean }
  | { kind: "positionSet"; id: number; t: number; hedgePosition: number };

export interface HedgeState {
  t: number;
  price: number; // oracle = pool price in this fixture, USDC per ETH
  // strategy (single active range)
  liquidity: number;
  pa: number;
  pb: number;
  idleUsdc: number;
  idleEth: number;
  deposits: number; // capital deposited, for "NAV vs deposits"
  // RiskEngine.riskState (Δ part)
  deltaBook: number;
  hedgePosition: number;
  lastSwap: number;
  // venue, as the keeper sees it live
  venuePosition: number;
  venueEquity: number;
  venueMargin: number;
  fundingPaid: number;
  latest: HedgeReport;
  // keeper
  pending: { since: number; fillAt: number; eventId: number } | null;
  accruedCosts: number;
  feed: HedgeEvent[];
  seq: number;
}

/** Demo action: move the price by this many bps over the next second. */
export type HedgeAction = number;

const FEED_MAX = 40;
const P0 = 3000;

/** ETH held by a concentrated position with liquidity L in [pa, pb] at price p. */
export function positionEth(L: number, p: number, pa: number, pb: number) {
  const s = Math.sqrt(Math.min(Math.max(p, pa), pb));
  return L * (1 / s - 1 / Math.sqrt(pb));
}

export function positionUsdc(L: number, p: number, pa: number, pb: number) {
  const s = Math.sqrt(Math.min(Math.max(p, pa), pb));
  return L * (s - Math.sqrt(pa));
}

export function nav(s: HedgeState): NavBreakdown {
  const positionValue = positionEth(s.liquidity, s.price, s.pa, s.pb) * s.price + positionUsdc(s.liquidity, s.price, s.pa, s.pb);
  const idleEthValue = s.idleEth * s.price;
  const hedgeEquity = s.latest.equityUsdc;
  const marginInTransit = 0;
  const total = Math.max(0, positionValue + s.idleUsdc + idleEthValue + hedgeEquity + marginInTransit - s.accruedCosts);
  return { positionValue, idleUsdc: s.idleUsdc, idleEthValue, hedgeEquity, marginInTransit, accruedCosts: s.accruedCosts, total };
}

export function hedgeBand(s: HedgeState, p: HedgeParams = HEDGE_PARAMS) {
  return (p.bandEthPer10k * nav(s).total) / 10_000;
}

function initial(t: number, p: HedgeParams): HedgeState {
  const pa = P0 * (1 - p.widthBelowBps / 1e4);
  const pb = P0 * (1 + p.widthAboveBps / 1e4);
  const lpCapital = 7500;
  const s0 = Math.sqrt(P0);
  const liquidity = lpCapital / (2 * s0 - P0 / Math.sqrt(pb) - Math.sqrt(pa));
  const deltaBook = positionEth(liquidity, P0, pa, pb);
  const hedge = -Math.round(deltaBook * 100) / 100;
  const margin = 1000;
  const latest: HedgeReport = {
    position: hedge,
    equityUsdc: margin,
    marginBalanceUsdc: margin,
    fundingPaidUsdc: 0,
    cumulativeDepositsUsdc: margin,
    cumulativeWithdrawalsUsdc: 0,
    timestamp: t,
    nonce: 1,
  };
  return {
    t,
    price: P0,
    liquidity,
    pa,
    pb,
    idleUsdc: 1500,
    idleEth: 0,
    deposits: 10_000,
    deltaBook,
    hedgePosition: hedge,
    lastSwap: t,
    venuePosition: hedge,
    venueEquity: margin,
    venueMargin: margin,
    fundingPaid: 0,
    latest,
    pending: null,
    accruedCosts: 0,
    feed: [],
    seq: 0,
  };
}

function step(prev: HedgeState, rng: Rng, p: HedgeParams, forcedBps?: number): HedgeState {
  const s: HedgeState = { ...prev, t: prev.t + 1 };
  const events: HedgeEvent[] = [];
  const t = s.t;

  // Price: noise with a slow pull back to 3,000 so the demo stays inside the range.
  // Now and then a sharp repricing (0.6–1.4%) pushes the gap past the band.
  const pull = -0.003 * Math.log(prev.price / P0) * 1e4;
  const jump = rng() < 1 / 200 ? (rng() < 0.5 ? -1 : 1) * (60 + rng() * 80) : 0;
  const bps = forcedBps ?? gaussian(rng) * 3 + pull + jump;
  s.price = prev.price * (1 + bps / 1e4);

  // Venue marks to market every second; funding accrues on the notional.
  s.venueEquity = prev.venueEquity + s.venuePosition * (s.price - prev.price);
  const funding = Math.abs(s.venuePosition) * s.price * p.fundingPerSecond;
  s.venueEquity -= funding;
  s.fundingPaid = prev.fundingPaid + funding;
  s.accruedCosts = prev.accruedCosts + 0.0004; // keeper gas and venue fees, ≈ $1.44 / hour

  // Swaps: the RiskEngine recomputes Δ_book; the hook raises a hedge intent while |gap| > band.
  const swaps = poisson(rng, 0.5) + (forcedBps !== undefined ? 1 : 0);
  if (swaps > 0) {
    s.deltaBook = positionEth(s.liquidity, s.price, s.pa, s.pb) + s.idleEth;
    s.lastSwap = t;
    const gap = s.deltaBook + s.hedgePosition;
    const band = hedgeBand(s, p);
    if (Math.abs(gap) > band) {
      if (!s.pending) {
        const id = ++s.seq;
        const [lo, hi] = p.keeperDelayS;
        s.pending = { since: t, fillAt: t + lo + Math.floor(rng() * (hi - lo + 1)), eventId: id };
        events.push({ kind: "intent", id, t, deltaBook: s.deltaBook, hedgePosition: s.hedgePosition, gap, band, swaps });
      } else {
        // Same pending intent: count the swaps that raised it again.
        const eventId = s.pending.eventId;
        s.feed = s.feed.map((e) =>
          e.id === eventId && e.kind === "intent" ? { ...e, swaps: e.swaps + swaps, deltaBook: s.deltaBook, gap } : e,
        );
      }
    }
  }

  // Keeper fills on the venue and reports; the reporter pushes the position to the RiskEngine.
  const fill = s.pending && t >= s.pending.fillAt;
  const scheduled = t - s.latest.timestamp >= p.reportEveryS;
  if (fill) {
    const target = -Math.round(positionEth(s.liquidity, s.price, s.pa, s.pb) * 100) / 100;
    s.venueEquity -= Math.abs(target - s.venuePosition) * s.price * 0.00035; // taker fee
    s.venuePosition = target;
    s.pending = null;
  }
  if (fill || scheduled) {
    s.latest = {
      position: s.venuePosition,
      equityUsdc: s.venueEquity,
      marginBalanceUsdc: s.venueMargin,
      fundingPaidUsdc: s.fundingPaid,
      cumulativeDepositsUsdc: prev.latest.cumulativeDepositsUsdc,
      cumulativeWithdrawalsUsdc: prev.latest.cumulativeWithdrawalsUsdc,
      timestamp: t,
      nonce: prev.latest.nonce + 1,
    };
    events.push({ kind: "reported", id: ++s.seq, t, position: s.latest.position, equityUsdc: s.latest.equityUsdc, nonce: s.latest.nonce, rebalance: !!fill });
    if (s.latest.position !== s.hedgePosition) {
      s.hedgePosition = s.latest.position;
      events.push({ kind: "positionSet", id: ++s.seq, t, hedgePosition: s.hedgePosition });
    }
  }

  if (events.length) s.feed = [...events.reverse(), ...s.feed].slice(0, FEED_MAX);
  return s;
}

export function createHedgeStore(params: HedgeParams = HEDGE_PARAMS, seed = 0x5eed) {
  const store = createSimStore<HedgeState, HedgeAction>({
    init: (t0) => initial(t0, params),
    step: (s, rng, action) => step(s, rng, params, action),
    warmupS: 1200,
    seed,
  });
  return { ...store, params, movePrice: store.dispatch };
}
