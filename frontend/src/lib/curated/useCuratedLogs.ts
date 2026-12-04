"use client";

import { useEffect, useState } from "react";
import type { AbiEvent, Address, Hex, Log } from "viem";
import { usePublicClient } from "wagmi";
import { unichainSepolia } from "@/lib/protocol/chain";
import { CURATED_ADDRESSES, IS_FIXTURE } from "./addresses";
import type { ActivityEntry, CuratedEvent } from "./types";

const LOOKBACK_BLOCKS = 10_000n;
const CHUNK = 1_000n; // public RPCs reject larger getLogs ranges
const POLL_MS = 6000;
const MAX_ENTRIES = 40;

type DecodedLog = Log & { eventName?: string; args?: Record<string, unknown> };

/** Turn a decoded log into one of the curated events the screens list. */
function toEvent(log: DecodedLog): CuratedEvent | null {
  const a = (log.args ?? {}) as Record<string, never>;
  switch (log.eventName) {
    case "Deposit":
      return { kind: "Deposit", assets: a.assets, shares: a.shares };
    case "Withdraw":
      return { kind: "Withdraw", assets: a.assets, shares: a.shares };
    case "DepositReceived":
      return { kind: "DepositReceived", assets: a.assets };
    case "IdleDeployed":
      return { kind: "IdleDeployed", usdcIn: a.usdcIn, ethBought: a.ethBought, liquidityAdded: a.liquidityAdded };
    case "OutOfRange":
      return { kind: "OutOfRange", tick: a.tick, tickLower: a.tickLower, tickUpper: a.tickUpper };
    case "Recentred":
      return {
        kind: "Recentred",
        oldTickLower: a.oldTickLower,
        oldTickUpper: a.oldTickUpper,
        newTickLower: a.newTickLower,
        newTickUpper: a.newTickUpper,
        liquidity: a.liquidity,
        method: a.method,
        swapAmountIn: a.swapAmountIn,
        swapAmountOut: a.swapAmountOut,
      };
    case "SwapClassified":
      return {
        kind: "SwapClassified",
        zeroForOne: a.zeroForOne,
        amount0: a.amount0,
        amount1: a.amount1,
        feePips: a.feePips,
        multiplierWad: a.multiplierWad,
        flagged: a.flagged,
        oracleAge: a.oracleAge,
        reason: a.reason,
      };
    case "Alert":
      return { kind: "Alert", code: Number(a.code), value: a.value };
    case "HedgeIntentRaised":
      return {
        kind: "HedgeIntentRaised",
        source: log.address?.toLowerCase() === CURATED_ADDRESSES.strategy.toLowerCase() ? "strategy" : "hook",
        intent: a.intent,
      };
    case "HedgeReported":
      return {
        kind: "HedgeReported",
        position: a.position,
        equityUsdc: a.equityUsdc,
        marginBalanceUsdc: a.marginBalanceUsdc,
        fundingPaidUsdc: a.fundingPaidUsdc,
        cumulativeDepositsUsdc: a.cumulativeDepositsUsdc,
        cumulativeWithdrawalsUsdc: a.cumulativeWithdrawalsUsdc,
        timestamp: a.timestamp,
        nonce: a.nonce,
      };
    case "HedgePositionSet":
      return { kind: "HedgePositionSet", hedgePosition: a.hedgePosition };
    case "PriceUpdated":
      return {
        kind: "PriceUpdated",
        price: a.price,
        lastMoveDirection: a.lastMoveDirection,
        lastMoveSizeBps: a.lastMoveSizeBps,
        signerCount: a.signerCount,
      };
    case "UpdateHeld":
      return { kind: "UpdateHeld", price: a.price, changeBps: a.changeBps, allowedBps: a.allowedBps };
    case "SurchargePausedSet":
      return { kind: "SurchargePausedSet", paused: a.paused };
    default:
      return null;
  }
}

/**
 * Chain mode: recent events of the given contracts, newest first, polled every
 * 6 s over the last ~10,000 blocks (same approach as the reference event tape).
 * Fixture mode: disabled (the screens read the fixture history instead).
 */
export function useCuratedLogs(addresses: readonly Address[], events: readonly AbiEvent[]) {
  const client = usePublicClient({ chainId: unichainSepolia.id });
  const [entries, setEntries] = useState<ActivityEntry[]>([]);
  const [status, setStatus] = useState<"loading" | "live" | "error">("loading");
  const key = addresses.join(",") + events.map((e) => e.name).join(",");

  useEffect(() => {
    if (IS_FIXTURE || !client || addresses.length === 0) return;
    let cancelled = false;
    let fromBlock: bigint | undefined;

    const fetchLogs = async () => {
      try {
        const latest = await client.getBlockNumber();
        const start = fromBlock ?? (latest > LOOKBACK_BLOCKS ? latest - LOOKBACK_BLOCKS : 0n);
        if (start > latest) return;
        const logs: DecodedLog[] = [];
        for (let to = latest; to >= start; to -= CHUNK) {
          const from = to - CHUNK + 1n > start ? to - CHUNK + 1n : start;
          const chunk = await client.getLogs({ address: [...addresses], events: [...events], fromBlock: from, toBlock: to });
          logs.push(...(chunk as DecodedLog[]));
          if (from === start) break;
        }
        const next: ActivityEntry[] = [];
        for (const log of logs) {
          const event = toEvent(log);
          if (!event) continue;
          next.push({
            key: `${log.transactionHash}-${log.logIndex}`,
            block: log.blockNumber ?? 0n,
            hash: (log.transactionHash ?? undefined) as Hex | undefined,
            event,
          });
        }
        fromBlock = latest + 1n;
        if (cancelled) return;
        setStatus("live");
        if (next.length) {
          setEntries((prev) => {
            const seen = new Set(prev.map((e) => e.key));
            return [...next.filter((e) => !seen.has(e.key)), ...prev]
              .sort((x, y) => (x.block === y.block ? 0 : x.block > y.block ? -1 : 1))
              .slice(0, MAX_ENTRIES);
          });
        }
      } catch {
        if (!cancelled) setStatus((s) => (s === "loading" ? "error" : s));
      }
    };

    fetchLogs();
    const id = setInterval(fetchLogs, POLL_MS);
    return () => {
      cancelled = true;
      clearInterval(id);
    };
    // `key` stands for the address and event lists.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [client, key]);

  return { entries, status };
}
