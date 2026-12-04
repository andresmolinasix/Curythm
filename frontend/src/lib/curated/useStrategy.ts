"use client";

import type { AbiEvent } from "viem";
import { useReadContracts } from "wagmi";
import { curatedHookAbi, curatedVaultAbi, strategyManagerAbi } from "./abis";
import { CURATED_ADDRESSES, IS_FIXTURE, isConfigured } from "./addresses";
import { FIXTURE_HEDGE, FIXTURE_RANGE_CONFIG } from "./fixtures";
import { priceToTick, oraclePriceToNumber } from "./math";
import { fixtureNavTotal, useFixture } from "./store";
import type { ActivityEntry, NavBreakdown, Position, ReadStatus } from "./types";
import { useCuratedLogs } from "./useCuratedLogs";

export interface RangeConfigView {
  widthBelowBps: bigint;
  widthAboveBps: bigint;
  edgeBufferBps: bigint;
  edgeDwell: bigint;
  method: number;
  maxSlippageBps: bigint;
  maxPoolOracleDeviationBps: bigint;
}

export interface StrategyView {
  /** "guard": `nav()` reverted (stale/held oracle or pool-vs-oracle deviation above the bound). */
  status: ReadStatus;
  nav?: NavBreakdown;
  position?: Position;
  /** `targetRange()`: where the policy would centre now. */
  targetRange?: { tickLower: number; tickUpper: number };
  /** `shouldRecentre()`: reason 0 none, 1 out of band, 2 edge dwell elapsed. */
  recentre?: { needed: boolean; reason: number };
  rangeConfig?: RangeConfigView;
  bufferTargetBps?: bigint;
  /** Hedge venue report (fixture only; chain mode has no reporter read here). Not part of NAV in the demo. */
  hedge?: { positionEth: bigint; equityUsdc: bigint };
  /** LP fees earned since inception (fixture: RiskEngine counters of the run). */
  fees?: { flaggedFeesUsdc: bigint; unflaggedFeesUsdc: bigint };
  activity: ActivityEntry[];
  activityStatus: "loading" | "live" | "error";
}

const STRATEGY_EVENTS = [
  ...strategyManagerAbi.filter((x) => x.type === "event"),
  ...curatedHookAbi.filter((x) => x.type === "event" && x.name === "OutOfRange"),
] as unknown as AbiEvent[];

/** Fixture `targetRange()`: [floor(tick(P·(1 − below))), ceil(tick(P·(1 + above)))], aligned to spacing 60. */
function fixtureTargetRange(price: number) {
  const below = 1 - Number(FIXTURE_RANGE_CONFIG.widthBelowBps) / 10_000;
  const above = 1 + Number(FIXTURE_RANGE_CONFIG.widthAboveBps) / 10_000;
  return {
    tickLower: Math.floor(priceToTick(price * below) / 60) * 60,
    tickUpper: Math.ceil(Math.ceil(Math.log((price * above) / 1e12) / Math.log(1.0001)) / 60) * 60,
  };
}

/** The strategy: NAV breakdown, the active range and the re-centre policy. */
export function useStrategy(): StrategyView {
  const { world } = useFixture();
  const chain = !IS_FIXTURE && isConfigured("strategy");
  const strategy = { address: CURATED_ADDRESSES.strategy, abi: strategyManagerAbi } as const;

  const reads = useReadContracts({
    allowFailure: true,
    contracts: [
      { ...strategy, functionName: "nav" },
      { ...strategy, functionName: "activePosition" },
      { ...strategy, functionName: "targetRange" },
      { ...strategy, functionName: "shouldRecentre" },
      { ...strategy, functionName: "rangeConfig" },
      { address: CURATED_ADDRESSES.vault, abi: curatedVaultAbi, functionName: "bufferTargetBps" },
    ],
    query: { enabled: chain, refetchInterval: 6000 },
  });
  const logs = useCuratedLogs(
    chain ? [CURATED_ADDRESSES.strategy, ...(isConfigured("hook") ? [CURATED_ADDRESSES.hook] : [])] : [],
    STRATEGY_EVENTS,
  );

  if (IS_FIXTURE) {
    const w = world;
    const guard = w.guardTripped;
    const nav: NavBreakdown = {
      positionValue: w.positionValue,
      idleUsdc: w.idleUsdc,
      idleEthValue: w.idleEthValue,
      hedgeEquity: 0n,
      marginInTransit: 0n,
      accruedCosts: 0n,
      total: fixtureNavTotal(w),
    };
    const price = oraclePriceToNumber(w.oraclePrice);
    const inBand = w.poolTick > w.position.tickLower && w.poolTick < w.position.tickUpper;
    return {
      status: guard ? "guard" : "ready",
      nav: guard ? undefined : nav,
      position: w.position,
      targetRange: guard ? undefined : fixtureTargetRange(price),
      recentre: guard ? undefined : { needed: !inBand, reason: inBand ? 0 : 1 },
      rangeConfig: FIXTURE_RANGE_CONFIG,
      bufferTargetBps: w.bufferTargetBps,
      hedge: FIXTURE_HEDGE,
      fees: { flaggedFeesUsdc: w.flaggedFeesUsdc, unflaggedFeesUsdc: w.unflaggedFeesUsdc },
      activity: w.activity.filter((e) => !["Deposit", "Withdraw", "SwapClassified"].includes(e.event.kind)).reverse(),
      activityStatus: "live",
    };
  }

  const d = reads.data;
  const ok = <T,>(i: number) => (d?.[i]?.status === "success" ? (d[i].result as T) : undefined);
  const nav = ok<NavBreakdown>(0);
  const position = ok<Position>(1);
  const target = ok<readonly [number, number]>(2);
  const recentre = ok<readonly [boolean, number]>(3);
  let status: ReadStatus = "loading";
  if (!chain || reads.isError) status = "error";
  else if (d) status = position === undefined ? "error" : nav === undefined ? "guard" : "ready";

  return {
    status,
    nav,
    position,
    targetRange: target ? { tickLower: target[0], tickUpper: target[1] } : undefined,
    recentre: recentre ? { needed: recentre[0], reason: recentre[1] } : undefined,
    rangeConfig: ok<RangeConfigView>(4),
    bufferTargetBps: ok<bigint>(5),
    activity: logs.entries,
    activityStatus: logs.status,
  };
}
