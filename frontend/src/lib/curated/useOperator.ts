"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import type { Hex } from "viem";
import { IS_FIXTURE } from "./addresses";
import { BPS, toRaw } from "./math";
import { fixtureNavTotal, fixturePoolPrice, useFixture, type FixtureAction, type FixtureWorld } from "./store";

export type OperatorAction = "push-price" | "deploy-idle" | "swap" | "out-of-range" | "recentre" | "report-hedge";

export interface StepRun {
  state: "running" | "done" | "error";
  message: string;
  hash?: Hex;
  at: number;
}

export interface OperatorServerStatus {
  ok: boolean;
  enabled?: boolean;
  error?: string;
  chainId?: number;
  keeper?: string | null;
  signerKeys?: number;
  oracleAgeSeconds?: number;
  heldSince?: string | null;
}

export interface OperatorLogLine {
  id: number;
  at: number;
  text: string;
  tone: "ok" | "error" | "info";
  hash?: Hex;
}

/** Fixture: whether a keeper step has anything to do (the contracts would revert or no-op otherwise). */
function applicable(action: OperatorAction, w: FixtureWorld): boolean {
  const p = w.position;
  switch (action) {
    case "deploy-idle":
      return w.idleUsdc > (fixtureNavTotal(w) * w.bufferTargetBps) / BPS;
    case "out-of-range":
      return p.liquidity > 0n && w.poolTick < p.tickUpper;
    case "recentre":
      return p.liquidity > 0n && (w.poolTick < p.tickLower || w.poolTick >= p.tickUpper);
    default:
      return true;
  }
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** The 8 steps of the lifecycle demo. */
export const DEMO_STEPS = [
  { n: 1, title: "Deposit 10,000 USDC", who: "Depositor (Vault page)" },
  { n: 2, title: "Deploy idle USDC into the range", who: "Keeper" },
  { n: 3, title: "Signed oracle update: +7 bps", who: "Oracle signers" },
  { n: 4, title: "Two swaps: with the move (0.60%), against it (0.30%)", who: "Trader" },
  { n: 5, title: "Accounting and hedge intent", who: "Hook + RiskEngine" },
  { n: 6, title: "Hedge keeper shorts the gap; sell 0.01 ETH", who: "Hedge keeper" },
  { n: 7, title: "Price leaves the range; keeper re-centres", who: "Trader, signers, keeper" },
  { n: 8, title: "Redeem 10% of the shares", who: "Depositor (Vault page)" },
] as const;

/** Chain "play all": the keeper side of the 8 steps (deposits and redemptions stay with the user's wallet). */
const CHAIN_SEQUENCE: { step: number; action: OperatorAction; body?: Record<string, unknown>; label: string }[] = [
  { step: 2, action: "deploy-idle", label: "Deploy idle USDC" },
  { step: 3, action: "push-price", body: { mode: "up" }, label: "Push +7 bps" },
  { step: 4, action: "swap", body: { preset: "buy2000" }, label: "Buy ETH with 2,000 USDC" },
  { step: 4, action: "swap", body: { preset: "sell0.5" }, label: "Sell 0.5 ETH" },
  { step: 6, action: "report-hedge", label: "Report the hedge" },
  { step: 6, action: "swap", body: { preset: "sell0.01" }, label: "Sell 0.01 ETH" },
  { step: 7, action: "out-of-range", label: "Push the price out of range" },
  { step: 7, action: "push-price", body: { mode: "follow" }, label: "Oracle follows the pool" },
  { step: 7, action: "recentre", label: "Re-centre" },
];

export const PLAY_PAUSE_MS = 2500;

/**
 * Fixture mode: the keeper steps drive the shared demo world. Chain mode: they call the server-side route handlers
 * (`/api/operator/*`); nothing is signed in the browser.
 */
export function useOperator() {
  const { world, dispatch } = useFixture();
  const [runs, setRuns] = useState<Record<string, StepRun>>({});
  const [log, setLog] = useState<OperatorLogLine[]>([]);
  const [server, setServer] = useState<OperatorServerStatus | null>(null);
  const [playing, setPlaying] = useState<number | null>(null);
  const [chainStep, setChainStep] = useState<number | null>(null);
  const stop = useRef(false);
  const worldRef = useRef(world);
  useEffect(() => {
    worldRef.current = world;
  }, [world]);

  // Chain mode: poll the server status (enabled, chain, oracle age).
  useEffect(() => {
    if (IS_FIXTURE) return;
    let cancelled = false;
    const poll = async () => {
      try {
        const res = await fetch("/api/operator/status", { cache: "no-store" });
        const json = (await res.json()) as OperatorServerStatus;
        if (!cancelled) setServer(json);
      } catch {
        if (!cancelled) setServer({ ok: false, error: "Can't reach the operator routes." });
      }
    };
    void poll();
    const id = setInterval(poll, 3000);
    return () => {
      cancelled = true;
      clearInterval(id);
    };
  }, []);

  const addLog = useCallback((text: string, tone: OperatorLogLine["tone"], hash?: Hex) => {
    setLog((l) => [{ id: Date.now() + Math.random(), at: Date.now(), text, tone, hash }, ...l].slice(0, 40));
  }, []);

  /** Fixture: the store action for an operator call. */
  const fixtureAction = (action: OperatorAction, body: Record<string, unknown> = {}): FixtureAction | null => {
    const w = worldRef.current;
    const atMs = Date.now();
    switch (action) {
      case "push-price": {
        if (body.mode === "follow") return { type: "push", atMs, price: toRaw(fixturePoolPrice(w), 18) };
        const bps = body.mode === "up" ? 7 : body.mode === "down" ? -7 : Math.trunc(Number(body.bps));
        if (!Number.isFinite(bps) || bps === 0) return null;
        return { type: "push", atMs, price: (w.oraclePrice * BigInt(10_000 + bps)) / 10_000n };
      }
      case "deploy-idle":
        return { type: "deployIdle", atMs };
      case "out-of-range":
        return { type: "pushOutOfRange", atMs };
      case "recentre":
        return { type: "recentre", atMs };
      case "report-hedge":
        return { type: "reportHedge", atMs };
      default:
        return null;
    }
  };

  const run = useCallback(
    async (id: string, action: OperatorAction, body: Record<string, unknown> = {}, label = id): Promise<boolean> => {
      setRuns((r) => ({ ...r, [id]: { state: "running", message: "Running…", at: Date.now() } }));
      if (IS_FIXTURE) {
        await sleep(450);
        const a = fixtureAction(action, body);
        const changed = a !== null && applicable(action, worldRef.current);
        if (a && changed) dispatch(a);
        const message = changed ? `${label}: done (simulated)` : `${label}: nothing to do in the current state`;
        setRuns((r) => ({ ...r, [id]: { state: changed ? "done" : "error", message, at: Date.now() } }));
        addLog(message, changed ? "ok" : "info");
        return changed;
      }
      try {
        const res = await fetch(`/api/operator/${action}`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify(body),
        });
        const json = (await res.json()) as { ok: boolean; error?: string; hash?: Hex; held?: boolean; changeBps?: string };
        if (!json.ok) throw new Error(json.error ?? `HTTP ${res.status}`);
        const message = `${label}: confirmed${json.held ? " · held by the change bound (heldSince set)" : ""}${json.changeBps ? ` · ${json.changeBps} bps` : ""}`;
        setRuns((r) => ({ ...r, [id]: { state: "done", message, hash: json.hash, at: Date.now() } }));
        addLog(message, "ok", json.hash);
        return true;
      } catch (e) {
        const message = `${label}: ${e instanceof Error ? e.message : "failed"}`;
        setRuns((r) => ({ ...r, [id]: { state: "error", message, at: Date.now() } }));
        addLog(message, "error");
        return false;
      }
    },
    [addLog, dispatch],
  );

  const playAll = useCallback(async () => {
    stop.current = false;
    if (IS_FIXTURE) {
      addLog("Play all: the lifecycle run from an empty vault", "info");
      for (let step = 0; step <= 8; step++) {
        if (stop.current) break;
        setPlaying(step);
        dispatch({ type: "replayStep", step, atMs: Date.now() });
        if (step > 0) addLog(`Step ${step} · ${DEMO_STEPS[step - 1].title}`, "ok");
        await sleep(step === 0 ? 600 : PLAY_PAUSE_MS);
      }
      setPlaying(null);
      return;
    }
    addLog("Play all: the keeper side of the run (deposit and redeem on the Vault page)", "info");
    for (const s of CHAIN_SEQUENCE) {
      if (stop.current) break;
      setPlaying(s.step);
      const ok = await run(`play-${s.label}`, s.action, s.body, s.label);
      if (!ok) {
        addLog("Play all stopped at the first error", "error");
        break;
      }
      setChainStep(s.step);
      await sleep(PLAY_PAUSE_MS);
    }
    setPlaying(null);
  }, [addLog, dispatch, run]);

  const stopPlay = useCallback(() => {
    stop.current = true;
  }, []);

  return {
    runs,
    log,
    server,
    playing,
    currentStep: IS_FIXTURE ? world.demoStep : chainStep,
    run,
    playAll,
    stopPlay,
  };
}
