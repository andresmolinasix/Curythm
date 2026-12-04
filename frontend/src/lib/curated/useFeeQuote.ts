"use client";

import type { AbiEvent } from "viem";
import { useReadContract } from "wagmi";
import { curatedHookAbi } from "./abis";
import { CURATED_ADDRESSES, IS_FIXTURE, isConfigured } from "./addresses";
import { quoteFeeFixture, surchargeSecondsLeft } from "./math";
import { useFixture } from "./store";
import type { ActivityEntry, FeeQuote, LastMove } from "./types";
import { useCuratedLogs } from "./useCuratedLogs";
import { useOracle } from "./useOracle";

export interface FeeQuoteView {
  status: "loading" | "ready" | "error";
  /** `quoteFee(zeroForOne, amountSpecified)`. */
  quote?: FeeQuote;
  /** The oracle's last > 5 bps move, and how long ago it ended. */
  lastMove?: LastMove;
  moveAgeSeconds?: number;
  /** Seconds left in the 12 s surcharge window (0 = closed). */
  secondsLeft: number;
}

/**
 * The fee a swap would pay right now. `amountSpecified` follows v4: negative =
 * exact input. Polls every second in chain mode; recomputes on every clock tick
 * in fixture mode.
 */
export function useFeeQuote(zeroForOne: boolean, amountSpecified: bigint): FeeQuoteView {
  const { world } = useFixture();
  const oracle = useOracle();
  const chain = !IS_FIXTURE && isConfigured("hook");
  const read = useReadContract({
    address: CURATED_ADDRESSES.hook,
    abi: curatedHookAbi,
    functionName: "quoteFee",
    args: [zeroForOne, amountSpecified],
    query: { enabled: chain, refetchInterval: 1000 },
  });

  const lastMove = oracle.oracle?.lastMove;
  const now = oracle.nowSeconds;
  const secondsLeft = lastMove && now ? surchargeSecondsLeft(lastMove, now) : 0;
  const moveAgeSeconds = lastMove && now && lastMove.timestamp > 0n ? Math.max(0, now - Number(lastMove.timestamp)) : undefined;

  if (IS_FIXTURE) {
    if (!lastMove || !now) return { status: "loading", secondsLeft: 0 };
    return {
      status: "ready",
      quote: quoteFeeFixture(zeroForOne, lastMove, now, world.surchargePaused, oracle.ageSeconds ?? 0),
      lastMove,
      moveAgeSeconds,
      secondsLeft,
    };
  }

  const q = read.data;
  return {
    status: read.isError ? "error" : q ? "ready" : "loading",
    quote: q ? { feePips: q[0], multiplierWad: q[1], reason: q[2] } : undefined,
    lastMove,
    moveAgeSeconds,
    secondsLeft,
  };
}

const SWAP_EVENTS = curatedHookAbi.filter((x) => x.type === "event" && x.name === "SwapClassified") as unknown as AbiEvent[];

/** Recent `SwapClassified` events (newest first). */
export function useSwapActivity(): { entries: ActivityEntry[]; status: "loading" | "live" | "error" } {
  const { world } = useFixture();
  const logs = useCuratedLogs(!IS_FIXTURE && isConfigured("hook") ? [CURATED_ADDRESSES.hook] : [], SWAP_EVENTS);
  if (IS_FIXTURE) {
    return { entries: world.activity.filter((e) => e.event.kind === "SwapClassified").reverse(), status: "live" };
  }
  return logs;
}
