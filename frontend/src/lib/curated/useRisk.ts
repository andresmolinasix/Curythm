"use client";

import type { AbiEvent } from "viem";
import { useReadContracts } from "wagmi";
import {
  curatedHookAbi,
  curatedHookRiskAbi,
  guardianAbi,
  hedgeIntentEventAbi,
  hedgeReporterAbi,
  priceOracleSafetyAbi,
  riskEngineAbi,
  strategyManagerAbi,
  timeWindowTriggerAbi,
} from "./abis";
import { CURATED_ADDRESSES, IS_FIXTURE, isConfigured } from "./addresses";
import { FIXTURE_HOOK_CONFIG, FIXTURE_RANGE_CONFIG, FIXTURE_TRIGGER } from "./fixtures";
import {
  BAND_ETH_PER_10K_WAD,
  ORACLE_MAX_CHANGE_BPS,
  ORACLE_QUORUM,
  ORACLE_RECOVERY_BPS_PER_S,
  ORACLE_SIGNERS,
  SURCHARGE_MODE,
} from "./math";
import { fixtureGuard, useFixture, type GuardReason } from "./store";
import type { ActivityEntry, GuardianState, HedgeIntent, HedgeReport, HookConfig, RiskState } from "./types";
import { clockStartedAt, useNow } from "./useClock";
import { useCuratedLogs } from "./useCuratedLogs";
import { useOracle, type OracleView } from "./useOracle";

type LogStatus = "loading" | "live" | "error";

/** Hook parameters the screens need (a subset of `config()`). */
export type HookParams = Pick<HookConfig, "baseFee" | "maxMultiplierWad" | "oracleAlertAge" | "maxOracleAge" | "maxPoolOracleDeviationBps">;

const ok = <T,>(d: readonly { status: string; result?: unknown }[] | undefined, i: number) =>
  d?.[i]?.status === "success" ? (d[i].result as T) : undefined;

const fixtureEntries = (activity: ActivityEntry[], kinds: string[]) => activity.filter((e) => kinds.includes(e.event.kind)).reverse();

// --- Fees and toxic flow --------------------------------------------------------------------------

export interface FeesView {
  status: "loading" | "ready" | "error";
  /** `riskEngine.riskState()`. */
  risk?: RiskState;
  hook?: HookParams;
  surchargePaused?: boolean;
  /** TimeWindowTrigger `window()`, `moveBps()`, `kWad()`. */
  trigger?: { window: bigint; moveBps: bigint; kWad: bigint };
  swaps: ActivityEntry[];
  swapsStatus: LogStatus;
}

const SWAP_EVENTS = curatedHookAbi.filter((x) => x.type === "event" && x.name === "SwapClassified") as unknown as AbiEvent[];

export function useFees(): FeesView {
  const { world: w } = useFixture();
  const chain = !IS_FIXTURE;
  const reads = useReadContracts({
    allowFailure: true,
    contracts: [
      { address: CURATED_ADDRESSES.riskEngine, abi: riskEngineAbi, functionName: "riskState" },
      { address: CURATED_ADDRESSES.hook, abi: curatedHookRiskAbi, functionName: "config" },
      { address: CURATED_ADDRESSES.hook, abi: curatedHookRiskAbi, functionName: "surchargePaused" },
      { address: CURATED_ADDRESSES.trigger, abi: timeWindowTriggerAbi, functionName: "window" },
      { address: CURATED_ADDRESSES.trigger, abi: timeWindowTriggerAbi, functionName: "moveBps" },
      { address: CURATED_ADDRESSES.trigger, abi: timeWindowTriggerAbi, functionName: "kWad" },
    ],
    query: { enabled: chain && isConfigured("riskEngine"), refetchInterval: 6000 },
  });
  const logs = useCuratedLogs(chain && isConfigured("hook") ? [CURATED_ADDRESSES.hook] : [], SWAP_EVENTS);

  if (IS_FIXTURE) {
    return {
      status: "ready",
      risk: {
        swapCount: w.swapCount,
        flaggedSwapCount: w.flaggedSwapCount,
        flaggedVolumeUsdc: w.flaggedVolumeUsdc,
        unflaggedVolumeUsdc: w.unflaggedVolumeUsdc,
        flaggedFeesUsdc: w.flaggedFeesUsdc,
        unflaggedFeesUsdc: w.unflaggedFeesUsdc,
        oracleAlertCount: w.oracleAlertCount,
        oracleStaleCount: w.oracleStaleCount,
        failOpenCount: w.failOpenCount,
        deltaBook: w.deltaBook,
        hedgePosition: w.hedgePosition,
        lastUpdate: 0n,
      },
      hook: FIXTURE_HOOK_CONFIG,
      surchargePaused: w.surchargePaused,
      trigger: FIXTURE_TRIGGER,
      swaps: fixtureEntries(w.activity, ["SwapClassified"]),
      swapsStatus: "live",
    };
  }

  const d = reads.data;
  const win = ok<bigint>(d, 3);
  const move = ok<bigint>(d, 4);
  const k = ok<bigint>(d, 5);
  const risk = ok<RiskState>(d, 0);
  return {
    status: !isConfigured("riskEngine") || reads.isError ? "error" : risk ? "ready" : d ? "error" : "loading",
    risk,
    hook: ok<HookConfig>(d, 1),
    surchargePaused: ok<boolean>(d, 2),
    trigger: win !== undefined && move !== undefined && k !== undefined ? { window: win, moveBps: move, kWad: k } : undefined,
    swaps: logs.entries,
    swapsStatus: logs.status,
  };
}

// --- Hedge -----------------------------------------------------------------------------------------

export interface HedgeView {
  status: "loading" | "ready" | "error";
  /** Δ_book and the perp position (ETH 1e18; negative = short), from `riskState()`. */
  deltaBook?: bigint;
  hedgePosition?: bigint;
  /** `hedgeBand()`: ETH 1e18, scaled to LP capital. */
  band?: bigint;
  bandPer10kWad?: bigint;
  /** `hedgeReporter.latest()` (undefined before the first report). */
  report?: HedgeReport;
  reportAgeSeconds?: number;
  maxReportAge?: bigint;
  lastIntent?: { intent: HedgeIntent; source: "hook" | "strategy"; label?: string };
  events: ActivityEntry[];
  eventsStatus: LogStatus;
}

const HEDGE_EVENTS = [
  ...hedgeIntentEventAbi,
  ...hedgeReporterAbi.filter((x) => x.type === "event"),
  ...riskEngineAbi.filter((x) => x.type === "event"),
] as unknown as AbiEvent[];
const HEDGE_KINDS = ["HedgeIntentRaised", "HedgeReported", "HedgePositionSet"];

function lastIntentOf(entries: ActivityEntry[]): HedgeView["lastIntent"] {
  for (const e of entries) {
    if (e.event.kind === "HedgeIntentRaised") return { intent: e.event.intent, source: e.event.source, label: e.label };
  }
  return undefined;
}

export function useHedge(): HedgeView {
  const { world: w } = useFixture();
  const now = useNow();
  const chain = !IS_FIXTURE;
  const reads = useReadContracts({
    allowFailure: true,
    contracts: [
      { address: CURATED_ADDRESSES.riskEngine, abi: riskEngineAbi, functionName: "riskState" },
      { address: CURATED_ADDRESSES.riskEngine, abi: riskEngineAbi, functionName: "hedgeBand" },
      { address: CURATED_ADDRESSES.riskEngine, abi: riskEngineAbi, functionName: "bandEthPer10kWad" },
      { address: CURATED_ADDRESSES.hedgeReporter, abi: hedgeReporterAbi, functionName: "latest" },
      { address: CURATED_ADDRESSES.hedgeReporter, abi: hedgeReporterAbi, functionName: "maxReportAge" },
    ],
    query: { enabled: chain && isConfigured("riskEngine"), refetchInterval: 6000 },
  });
  const sources = chain
    ? (["hook", "strategy", "hedgeReporter", "riskEngine"] as const).filter((c) => isConfigured(c)).map((c) => CURATED_ADDRESSES[c])
    : [];
  const logs = useCuratedLogs(sources, HEDGE_EVENTS);
  const nowS = Math.floor(now / 1000);

  if (IS_FIXTURE) {
    const events = fixtureEntries(w.activity, HEDGE_KINDS);
    const reportAtMs = w.reportAtMs ?? clockStartedAt() - 105_000;
    const report = w.hedgeReport ? { ...w.hedgeReport, timestamp: BigInt(Math.floor(reportAtMs / 1000)) } : undefined;
    return {
      status: "ready",
      deltaBook: w.deltaBook,
      hedgePosition: w.hedgePosition,
      band: w.hedgeBand,
      bandPer10kWad: BAND_ETH_PER_10K_WAD,
      report,
      reportAgeSeconds: report && now ? Math.max(0, Math.floor((now - reportAtMs) / 1000)) : undefined,
      maxReportAge: 3600n,
      lastIntent: lastIntentOf(events),
      events,
      eventsStatus: "live",
    };
  }

  const d = reads.data;
  const risk = ok<RiskState>(d, 0);
  const report = ok<HedgeReport>(d, 3);
  const hasReport = report && report.nonce > 0n;
  return {
    status: !isConfigured("riskEngine") || reads.isError ? "error" : risk ? "ready" : d ? "error" : "loading",
    deltaBook: risk?.deltaBook,
    hedgePosition: risk?.hedgePosition,
    band: ok<bigint>(d, 1),
    bandPer10kWad: ok<bigint>(d, 2),
    report: hasReport ? report : undefined,
    reportAgeSeconds: hasReport && nowS ? Math.max(0, nowS - Number(report.timestamp)) : undefined,
    maxReportAge: ok<bigint>(d, 4),
    lastIntent: lastIntentOf(logs.entries),
    events: logs.entries,
    eventsStatus: logs.status,
  };
}

// --- Oracle and safety ------------------------------------------------------------------------------

export interface SafetyView {
  oracle: OracleView;
  quorum?: bigint;
  signers?: bigint;
  /** Signatures on the last update (`PriceUpdated.signerCount`). */
  lastSignerCount?: bigint;
  maxChangeBps?: bigint;
  recoveryRateBps?: bigint;
  hook?: HookParams;
  /** NAV guard bound (`rangeConfig().maxPoolOracleDeviationBps`). */
  navGuardBps?: bigint;
  surchargePaused?: boolean;
  guardian?: GuardianState;
  /** `setBy(flag)` for GUARDIAN_FLAG_* 1..5 (index 0 unused). */
  setBy?: (number | undefined)[];
  /** Fixture only: why the NAV guard trips now. */
  guardReasons?: GuardReason[];
  alerts: ActivityEntry[];
  oracleEvents: ActivityEntry[];
  logsStatus: LogStatus;
}

const SAFETY_EVENTS = [
  ...curatedHookRiskAbi.filter((x) => x.type === "event"),
  ...priceOracleSafetyAbi.filter((x) => x.type === "event"),
] as unknown as AbiEvent[];

export function useSafety(): SafetyView {
  const { world: w } = useFixture();
  const now = useNow();
  const oracle = useOracle();
  const chain = !IS_FIXTURE;
  const o = { address: CURATED_ADDRESSES.oracle, abi: priceOracleSafetyAbi } as const;
  const g = { address: CURATED_ADDRESSES.guardian, abi: guardianAbi } as const;
  const reads = useReadContracts({
    allowFailure: true,
    contracts: [
      { ...o, functionName: "quorum" },
      { ...o, functionName: "signerCount" },
      { ...o, functionName: "maxChangeBps" },
      { ...o, functionName: "recoveryRateBps" },
      { address: CURATED_ADDRESSES.hook, abi: curatedHookRiskAbi, functionName: "config" },
      { address: CURATED_ADDRESSES.hook, abi: curatedHookRiskAbi, functionName: "surchargePaused" },
      { address: CURATED_ADDRESSES.strategy, abi: strategyManagerAbi, functionName: "rangeConfig" },
      { ...g, functionName: "state" },
      { ...g, functionName: "setBy", args: [1] },
      { ...g, functionName: "setBy", args: [2] },
      { ...g, functionName: "setBy", args: [3] },
      { ...g, functionName: "setBy", args: [4] },
      { ...g, functionName: "setBy", args: [5] },
    ],
    query: { enabled: chain && isConfigured("oracle"), refetchInterval: 6000 },
  });
  const sources = chain ? (["hook", "oracle"] as const).filter((c) => isConfigured(c)).map((c) => CURATED_ADDRESSES[c]) : [];
  const logs = useCuratedLogs(sources, SAFETY_EVENTS);

  if (IS_FIXTURE) {
    const surchargeBy = w.surchargePaused ? w.surchargeSetBy : 0;
    const lastPrice = [...w.activity].reverse().find((e) => e.event.kind === "PriceUpdated");
    return {
      oracle,
      quorum: BigInt(ORACLE_QUORUM),
      signers: BigInt(ORACLE_SIGNERS),
      lastSignerCount: lastPrice?.event.kind === "PriceUpdated" ? lastPrice.event.signerCount : BigInt(ORACLE_QUORUM),
      maxChangeBps: BigInt(ORACLE_MAX_CHANGE_BPS),
      recoveryRateBps: BigInt(ORACLE_RECOVERY_BPS_PER_S),
      hook: FIXTURE_HOOK_CONFIG,
      navGuardBps: FIXTURE_RANGE_CONFIG.maxPoolOracleDeviationBps,
      surchargePaused: w.surchargePaused,
      guardian: {
        surchargeMode: w.surchargePaused ? SURCHARGE_MODE.OFF : SURCHARGE_MODE.NORMAL,
        fallbackActive: false,
        depositsPaused: w.depositsPaused,
        exitMode: false,
      },
      setBy: [undefined, surchargeBy, surchargeBy, 0, w.depositsPaused ? w.depositsSetBy : 0, 0],
      guardReasons: fixtureGuard(w, now).reasons,
      alerts: fixtureEntries(w.activity, ["Alert"]),
      oracleEvents: fixtureEntries(w.activity, ["PriceUpdated", "UpdateHeld", "SurchargePausedSet"]),
      logsStatus: "live",
    };
  }

  const d = reads.data;
  const rc = ok<{ maxPoolOracleDeviationBps: bigint }>(d, 6);
  const oracleEvents = logs.entries.filter((e) => ["PriceUpdated", "UpdateHeld", "SurchargePausedSet"].includes(e.event.kind));
  const lastPrice = oracleEvents.find((e) => e.event.kind === "PriceUpdated");
  return {
    oracle,
    quorum: ok<bigint>(d, 0),
    signers: ok<bigint>(d, 1),
    lastSignerCount: lastPrice?.event.kind === "PriceUpdated" ? lastPrice.event.signerCount : undefined,
    maxChangeBps: ok<bigint>(d, 2),
    recoveryRateBps: ok<bigint>(d, 3),
    hook: ok<HookConfig>(d, 4),
    surchargePaused: ok<boolean>(d, 5),
    navGuardBps: rc?.maxPoolOracleDeviationBps,
    guardian: ok<GuardianState>(d, 7),
    setBy: isConfigured("guardian") ? [undefined, ok<number>(d, 8), ok<number>(d, 9), ok<number>(d, 10), ok<number>(d, 11), ok<number>(d, 12)] : undefined,
    alerts: logs.entries.filter((e) => e.event.kind === "Alert"),
    oracleEvents,
    logsStatus: logs.status,
  };
}
