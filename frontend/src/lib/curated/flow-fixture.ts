/**
 * Fixture data for screen 4 (fees and toxic flow) until the stack is deployed (C1/C2).
 *
 * A one-second simulation that follows the contracts and ARCHITECTURE v1.5, so the screen behaves as it will
 * on-chain:
 * - the market price (Binance ETHUSDT ÷ USDCUSDT) moves every second, but the oracle is pushed only on a signal
 *   (a 1 s move above `moveBps`, which also records `lastMove`), a deviation (> 10 bps from the last push) or the
 *   300 s heartbeat (§6); `sizeBps` is rounded up;
 * - TimeWindowTrigger: a swap is surcharged (multiplier k) while `lastMove` is at most W seconds old and the swap
 *   trades in the move's direction: ETH buys (`zeroForOne == false`) after an up-move, ETH sells after a
 *   down-move. The price's own age doesn't matter for the signal;
 * - the hook alerts when the price is older than `oracleAlertAge` (330 s) and falls back to the base fee past
 *   `maxOracleAge` (360 s);
 * - RiskEngine.riskState keeps cumulative counters by class.
 *
 * Field names mirror the Solidity structs; amounts are plain numbers in USDC / ETH for display.
 */

import { createSimStore, gaussian, poisson, type Rng } from "./sim-store";

export const FEE_REASON = {
  BASE: 0,
  SURCHARGED: 1,
  ORACLE_FAILED: 2,
  ORACLE_STALE: 3,
  TRIGGER_FAILED: 4,
  SURCHARGE_PAUSED: 5,
} as const;

export const FEE_REASON_LABEL: Record<number, string> = {
  0: "Base fee",
  1: "Surcharged",
  2: "Oracle failed · base fee",
  3: "Oracle stale · base fee",
  4: "Trigger failed · base fee",
  5: "Surcharge paused · base fee",
};

/** Trigger, hook and push-rule parameters (TimeWindowTrigger defaults, HookConfig, ARCHITECTURE §12). */
export interface FlowParams {
  windowS: number; // W
  moveBps: number; // strict threshold on lastMove.sizeBps
  k: number; // multiplier, 2 = 2.0x
  baseFeePips: number; // 3000 = 0.30%
  oracleAlertAge: number; // s
  maxOracleAge: number; // s
  deviationBps: number; // off-chain push rule (G1)
  heartbeatS: number; // off-chain push rule (G1)
  surchargePaused: boolean;
}

export const FLOW_PARAMS: FlowParams = {
  windowS: 12,
  moveBps: 5,
  k: 2,
  baseFeePips: 3000,
  oracleAlertAge: 330,
  maxOracleAge: 360,
  deviationBps: 10,
  heartbeatS: 300,
  surchargePaused: false,
};

export interface LastMove {
  timestamp: number;
  direction: -1 | 0 | 1;
  sizeBps: number;
}

export interface OracleState {
  price: number; // USDC per ETH
  timestamp: number;
  lastMove: LastMove;
}

export interface RiskState {
  swapCount: number;
  flaggedSwapCount: number;
  flaggedVolumeUsdc: number;
  unflaggedVolumeUsdc: number;
  flaggedFeesUsdc: number;
  unflaggedFeesUsdc: number;
  oracleAlertCount: number;
  oracleStaleCount: number;
  failOpenCount: number;
  lastUpdate: number;
}

export interface SwapClassified {
  kind: "swap";
  id: number;
  t: number;
  zeroForOne: boolean; // true = selling ETH
  amountEth: number;
  amountUsdc: number;
  feePips: number;
  multiplier: number;
  flagged: boolean;
  oracleAge: number;
  reason: number;
}

export type PushReason = "signal" | "deviation" | "heartbeat";

export interface PriceUpdated {
  kind: "price";
  id: number;
  t: number;
  price: number;
  reason: PushReason;
  lastMove: LastMove;
}

export type FlowEvent = SwapClassified | PriceUpdated;

export interface FlowState {
  t: number; // simulation time, unix seconds
  market: number; // reference price off-chain, USDC per ETH
  oracle: OracleState;
  risk: RiskState;
  feed: FlowEvent[]; // newest first
  seq: number;
}

/** Demo action: a forced one-second market move in bps (the demo's "+7 bps" step). */
export type FlowAction = number;

const FEED_MAX = 60;

/** The side the trigger surcharges right now, or null when the window is closed. */
export function surchargedSide(oracle: OracleState, now: number, p: FlowParams = FLOW_PARAMS) {
  const m = oracle.lastMove;
  if (p.surchargePaused || m.direction === 0 || m.sizeBps <= p.moveBps) return null;
  if (now - m.timestamp > p.windowS) return null;
  // Up-move → ETH buys (zeroForOne = false) pay more; down-move → ETH sells.
  return { zeroForOne: m.direction < 0 };
}

function initial(t: number): FlowState {
  return {
    t,
    market: 3000,
    oracle: { price: 3000, timestamp: t, lastMove: { timestamp: 0, direction: 0, sizeBps: 0 } },
    risk: {
      swapCount: 0,
      flaggedSwapCount: 0,
      flaggedVolumeUsdc: 0,
      unflaggedVolumeUsdc: 0,
      flaggedFeesUsdc: 0,
      unflaggedFeesUsdc: 0,
      oracleAlertCount: 0,
      oracleStaleCount: 0,
      failOpenCount: 0,
      lastUpdate: 0,
    },
    feed: [],
    seq: 0,
  };
}

function step(prev: FlowState, rng: Rng, p: FlowParams, forcedMoveBps?: number): FlowState {
  const t = prev.t + 1;
  let seq = prev.seq;
  const events: FlowEvent[] = [];

  // Market: small noise every second, a sharp move now and then.
  const moveBps =
    forcedMoveBps ?? (rng() < 1 / 100 ? (rng() < 0.5 ? -1 : 1) * (6 + Math.floor(rng() * 7)) : gaussian(rng) * 1.6);
  const market = prev.market * (1 + moveBps / 1e4);
  const sizeBps = Math.ceil(Math.abs(moveBps));

  // Oracle push rule: signal, else deviation, else heartbeat.
  let oracle = prev.oracle;
  let reason: PushReason | null = null;
  let lastMove = oracle.lastMove;
  if (sizeBps > p.moveBps) {
    reason = "signal";
    lastMove = { timestamp: t, direction: moveBps > 0 ? 1 : -1, sizeBps };
  } else if (Math.abs(market / oracle.price - 1) * 1e4 > p.deviationBps) {
    reason = "deviation";
  } else if (t - oracle.timestamp >= p.heartbeatS) {
    reason = "heartbeat";
  }
  if (reason) {
    oracle = { price: market, timestamp: t, lastMove };
    events.push({ kind: "price", id: ++seq, t, price: market, reason, lastMove });
  }

  // Swaps: background flow on both sides, plus arbitrage on the stale side while the window is open.
  const side = surchargedSide(oracle, t, p);
  const background = poisson(rng, 0.5);
  const arb = side ? poisson(rng, 0.35) : 0;
  const risk = { ...prev.risk };

  for (let i = 0; i < background + arb; i++) {
    const isArb = i >= background && side !== null;
    const zeroForOne = isArb ? side.zeroForOne : rng() < 0.5;
    const amountUsdc = Math.round((isArb ? 800 + rng() * 5000 : 150 + rng() * 4000) * 100) / 100;
    const oracleAge = t - oracle.timestamp;

    let multiplier = 1;
    let feeReason: number = FEE_REASON.BASE;
    if (p.surchargePaused) {
      feeReason = FEE_REASON.SURCHARGE_PAUSED;
    } else if (oracleAge > p.maxOracleAge) {
      feeReason = FEE_REASON.ORACLE_STALE;
      risk.oracleStaleCount++;
    } else if (side && side.zeroForOne === zeroForOne) {
      multiplier = p.k;
      feeReason = FEE_REASON.SURCHARGED;
    }
    if (oracleAge > p.oracleAlertAge) risk.oracleAlertCount++;

    const feePips = Math.round(p.baseFeePips * multiplier);
    const fee = (amountUsdc * feePips) / 1e6;
    const flagged = multiplier > 1;

    risk.swapCount++;
    if (flagged) {
      risk.flaggedSwapCount++;
      risk.flaggedVolumeUsdc += amountUsdc;
      risk.flaggedFeesUsdc += fee;
    } else {
      risk.unflaggedVolumeUsdc += amountUsdc;
      risk.unflaggedFeesUsdc += fee;
    }
    risk.lastUpdate = t;

    events.push({
      kind: "swap",
      id: ++seq,
      t,
      zeroForOne,
      amountEth: amountUsdc / oracle.price,
      amountUsdc,
      feePips,
      multiplier,
      flagged,
      oracleAge,
      reason: feeReason,
    });
  }

  const feed = events.length ? [...events.reverse(), ...prev.feed].slice(0, FEED_MAX) : prev.feed;
  return { t, market, oracle, risk, feed, seq };
}

export function createFlowStore(params: FlowParams = FLOW_PARAMS, seed = 0xc0ffee) {
  const store = createSimStore<FlowState, FlowAction>({
    init: (t0) => initial(t0),
    step: (s, rng, action) => step(s, rng, params, action),
    warmupS: 900, // 15 minutes of history so the counters aren't empty on first paint
    seed,
  });
  return { ...store, params, pushMove: store.dispatch };
}
