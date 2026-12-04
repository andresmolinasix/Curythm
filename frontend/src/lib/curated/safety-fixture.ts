/**
 * Fixture data for screen 6 (oracle and safety) until the stack is deployed (C1/C2).
 *
 * Follows ARCHITECTURE v1.5 §5, §6, §9, §11, IGuardian and design/changes/A4-held-update.md:
 * - push rule: signal (> moveBps 1 s move), deviation (> 10 bps from the last push), heartbeat (300 s);
 * - per-update bound: allowed change = maxChangeBps + recoveryRateBps × Δt (Δt = seconds since the stored update).
 *   A bound-rejected update is HELD (A4): `heldSince` is set on the first rejection, UpdateHeld is emitted, the
 *   keeper resubmits, and the first accepted update clears it;
 * - NAV guard (StrategyManager.totalNav, used by deposit and withdraw): reverts OracleStale when the price is older
 *   than maxOracleAge or an update is held, and PoolOracleDeviation when |pool − oracle| > the deviation bound;
 * - the hook keeps pricing swaps from the stored state (fail-open: base fee once the price is stale) and emits
 *   Alert(code, value) on swaps that see an old price or a large pool/oracle gap;
 * - the Guardian's four flags are independent; depositsPaused and exitMode close deposits, withdrawals stay open.
 *
 * `maxPoolOracleDeviationBps` is set in E1 and isn't fixed yet: 50 bps here is a demo value.
 */

import { createSimStore, gaussian, type Rng } from "./sim-store";

export interface SafetyParams {
  quorum: number;
  signers: number;
  moveBps: number;
  deviationPushBps: number;
  heartbeatS: number;
  oracleAlertAge: number;
  maxOracleAge: number;
  maxChangeBps: number;
  recoveryRateBps: number;
  maxUpdateAge: number;
  maxPoolOracleDeviationBps: number; // demo value (E1)
  haircutBps: number;
}

export const SAFETY_PARAMS: SafetyParams = {
  quorum: 2,
  signers: 3,
  moveBps: 5,
  deviationPushBps: 10,
  heartbeatS: 300,
  oracleAlertAge: 330,
  maxOracleAge: 360,
  maxChangeBps: 150,
  recoveryRateBps: 5,
  maxUpdateAge: 60,
  maxPoolOracleDeviationBps: 50,
  haircutBps: 10,
};

export const SURCHARGE_MODE_LABEL = ["Normal · k up to 2.0×", "Reduced · k capped at 1.5×", "Off · base fee only"];
export const SET_BY_LABEL = ["—", "monitor", "guardian multisig"];

export const ALERT_LABEL: Record<number, string> = {
  1: "Oracle price older than the alert age",
  2: "Oracle price stale · base fee",
  3: "Oracle read failed",
  4: "Trigger failed",
  5: "RiskEngine call failed",
  6: "Pool and oracle disagree",
};

export interface GuardianState {
  surchargeMode: 0 | 1 | 2;
  fallbackActive: boolean;
  depositsPaused: boolean;
  exitMode: boolean;
  setBy: { surcharge: number; fallback: number; deposits: number; exit: number };
}

export type SafetyEvent =
  | { kind: "price"; id: number; t: number; price: number; reason: "signal" | "deviation" | "heartbeat" | "retry"; signerCount: number }
  | { kind: "held"; id: number; t: number; price: number; changeBps: number; allowedBps: number }
  | { kind: "alert"; id: number; t: number; code: number; value: number }
  | { kind: "surchargePaused"; id: number; t: number; paused: boolean }
  | { kind: "guardian"; id: number; t: number; text: string };

export interface SafetyState {
  t: number;
  market: number; // Binance ETHUSDT ÷ USDCUSDT
  pool: number; // pool price
  oracle: { price: number; timestamp: number; lastMoveT: number };
  heldSince: number; // 0 = nothing held
  heldAttempt: { price: number; changeBps: number; allowedBps: number } | null;
  updatersOnline: boolean;
  surchargePaused: boolean;
  guardian: GuardianState;
  alertsAt: Record<number, number>; // last emission per alert code, to keep the feed readable
  feed: SafetyEvent[];
  seq: number;
}

export type SafetyAction =
  | { type: "crash"; bps: number }
  | { type: "updaters"; online: boolean }
  | { type: "poolShock"; bps: number }
  | { type: "pauseDeposits"; paused: boolean };

const FEED_MAX = 50;

/** Omit over each member of a union (plain Omit collapses the union). */
type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;
const ALERT_EVERY_S = 30;

/** What the guards say right now. */
export function guards(s: SafetyState, p: SafetyParams = SAFETY_PARAMS) {
  const age = s.t - s.oracle.timestamp;
  const stale = age > p.maxOracleAge;
  const held = s.heldSince !== 0;
  const deviationBps = Math.abs(s.pool / s.oracle.price - 1) * 1e4;
  const deviates = deviationBps > p.maxPoolOracleDeviationBps;
  const navOk = !stale && !held && !deviates;
  const navError = stale || held ? "StrategyManager__OracleStale" : deviates ? "StrategyManager__PoolOracleDeviation" : null;
  return {
    age,
    stale,
    alerting: age > p.oracleAlertAge,
    held,
    heldFor: held ? s.t - s.heldSince : 0,
    deviationBps,
    deviates,
    navOk,
    navError,
    depositsOpen: navOk && !s.guardian.depositsPaused && !s.guardian.exitMode,
    withdrawalsOpen: navOk,
    // Swaps never stop: the hook fails open to the base fee.
    surchargeLive: !stale && !s.surchargePaused && s.guardian.surchargeMode !== 2,
  };
}

/** Allowed change for an update arriving now (A1 time-scaled bound). */
export function allowedChangeBps(s: SafetyState, p: SafetyParams = SAFETY_PARAMS) {
  return p.maxChangeBps + p.recoveryRateBps * (s.t - s.oracle.timestamp);
}

function initial(t: number): SafetyState {
  return {
    t,
    market: 3000,
    pool: 3000,
    oracle: { price: 3000, timestamp: t, lastMoveT: 0 },
    heldSince: 0,
    heldAttempt: null,
    updatersOnline: true,
    surchargePaused: false,
    guardian: { surchargeMode: 0, fallbackActive: false, depositsPaused: false, exitMode: false, setBy: { surcharge: 0, fallback: 0, deposits: 0, exit: 0 } },
    alertsAt: {},
    feed: [],
    seq: 0,
  };
}

function step(prev: SafetyState, rng: Rng, p: SafetyParams, action?: SafetyAction): SafetyState {
  const s: SafetyState = { ...prev, t: prev.t + 1, oracle: { ...prev.oracle }, guardian: { ...prev.guardian }, alertsAt: { ...prev.alertsAt } };
  const t = s.t;
  const events: SafetyEvent[] = [];
  const push = (e: DistributiveOmit<SafetyEvent, "id" | "t">) => events.push({ ...e, id: ++s.seq, t } as SafetyEvent);

  // Market and pool. Arbitrage pulls the pool toward the market.
  let moveBps = gaussian(rng) * 1.6 + (rng() < 1 / 120 ? (rng() < 0.5 ? -1 : 1) * (6 + rng() * 6) : 0);
  if (action?.type === "crash") moveBps = action.bps;
  s.market = prev.market * (1 + moveBps / 1e4);
  s.pool = prev.pool + (s.market - prev.pool) * (action?.type === "crash" ? 0.9 : 0.12);
  if (action?.type === "poolShock") s.pool = s.market * (1 + action.bps / 1e4);
  if (action?.type === "updaters") s.updatersOnline = action.online;
  if (action?.type === "pauseDeposits") {
    s.guardian.depositsPaused = action.paused;
    s.guardian.setBy = { ...s.guardian.setBy, deposits: action.paused ? 1 : 0 };
    push({ kind: "guardian", text: action.paused ? "DepositsPausedSet · paused by the monitor" : "DepositsPausedSet · unpaused" });
  }

  // Updaters: push on signal, deviation or heartbeat; resubmit every second while an update is held.
  if (s.updatersOnline) {
    const signal = Math.ceil(Math.abs(moveBps)) > p.moveBps;
    const changeBps = Math.abs(s.market / s.oracle.price - 1) * 1e4;
    const reason = s.heldSince
      ? "retry"
      : signal
        ? "signal"
        : changeBps > p.deviationPushBps
          ? "deviation"
          : t - s.oracle.timestamp >= p.heartbeatS
            ? "heartbeat"
            : null;
    if (reason) {
      const allowed = p.maxChangeBps + p.recoveryRateBps * (t - s.oracle.timestamp);
      if (changeBps > allowed) {
        if (!s.heldSince) {
          s.heldSince = t;
          push({ kind: "held", price: s.market, changeBps, allowedBps: allowed });
        } else if ((t - s.heldSince) % 15 === 0) {
          push({ kind: "held", price: s.market, changeBps, allowedBps: allowed });
        }
        s.heldAttempt = { price: s.market, changeBps, allowedBps: allowed };
      } else {
        s.oracle = { price: s.market, timestamp: t, lastMoveT: signal ? t : s.oracle.lastMoveT };
        s.heldSince = 0;
        s.heldAttempt = null;
        push({ kind: "price", price: s.market, reason, signerCount: p.quorum + (rng() < 0.6 ? 1 : 0) });
      }
    }
  }

  // Swaps carry the hook's alerts (one entry per code every 30 s while the condition lasts).
  if (rng() < 0.5) {
    const g = guards(s, p);
    const raise = (code: number, value: number) => {
      if (t - (s.alertsAt[code] ?? 0) < ALERT_EVERY_S) return;
      s.alertsAt[code] = t;
      push({ kind: "alert", code, value });
    };
    if (g.stale) raise(2, g.age);
    else if (g.alerting) raise(1, g.age);
    if (g.deviates) raise(6, Math.round(g.deviationBps));
  }

  if (events.length) s.feed = [...events.reverse(), ...prev.feed].slice(0, FEED_MAX);
  return s;
}

export function createSafetyStore(params: SafetyParams = SAFETY_PARAMS, seed = 0x0dac1e) {
  const store = createSimStore<SafetyState, SafetyAction>({
    init: (t0) => initial(t0),
    step: (s, rng, action) => step(s, rng, params, action),
    warmupS: 900,
    seed,
  });
  return { ...store, params };
}
