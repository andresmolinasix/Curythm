"use client";

import { useEffect, useState } from "react";
import { usePublicClient } from "wagmi";
import type { AbiEvent, Log } from "viem";
import { Panel } from "@/components/ui";
import { coverageStyle } from "@/components/coverage";
import { coverageHookAbi, reservePoolAbi } from "@/lib/protocol/abis";
import { COVERAGE_HOOK_ADDRESS, RESERVE_POOL_ADDRESS } from "@/lib/protocol/addresses";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatAddress, formatDivergence, formatUsdc, formatWad, formatWadUsd } from "@/lib/protocol/format";
import { cn } from "@/lib/utils";

const LOOKBACK_BLOCKS = 10_000n; // ~2.8 h on Unichain (1 s blocks)
const CHUNK = 1_000n; // public RPC rejects getLogs ranges above 1,000 blocks
const EVENTS = [...coverageHookAbi, ...reservePoolAbi].filter((item): item is AbiEvent & typeof item => item.type === "event");
const ADDRESSES = [COVERAGE_HOOK_ADDRESS, RESERVE_POOL_ADDRESS];
const POLL_MS = 6000;
const MAX_ENTRIES = 40;

interface Entry {
  key: string;
  block: bigint;
  text: string;
  tone?: string;
  hash?: string;
}

type DecodedLog = Log & { eventName?: string; args?: Record<string, unknown> };

function describe(log: DecodedLog): Pick<Entry, "text" | "tone"> | null {
  const a = (log.args ?? {}) as Record<string, never>;
  switch (log.eventName) {
    case "PositionOpened":
      return { text: `Position opened by ${formatAddress(a.registrant)}`, tone: "text-accent-ink" };
    case "PositionClosed":
      return { text: "Position closed" };
    case "PremiumAccrued":
      return { text: `Premium charged ${formatWadUsd(a.amount, 4)}` };
    case "PremiumDeposited":
      return { text: `Premium added to reserve ${formatUsdc(a.amount)}` };
    case "ClaimPaid":
      return { text: `Claim paid to ${formatAddress(a.to)} · ${formatUsdc(a.amount)}`, tone: "text-active" };
    case "LiabilityRecorded":
      return { text: `Claim recorded as owed · ${formatUsdc(a.residual)}`, tone: "text-partial" };
    case "CoverageStateChanged": {
      const s = coverageStyle(Number(a.state));
      return { text: `Coverage is now ${s.label.toLowerCase()}`, tone: s.text };
    }
    case "ILUpdated":
      return { text: `Impermanent loss updated ${formatDivergence(a.divergence, a.downside, 4)}` };
    case "AlphaRateUpdated":
      return { text: `Premium multiplier set to ${formatWad(a.newAlphaRate)}` };
    case "LambdaRateUpdated":
      return { text: `Market stress set to ${formatWad(a.newLambdaRate)}` };
    case "EpochSettled":
      return { text: `Settlement paid ${formatUsdc(a.totalPaid)} · ${formatUsdc(a.remainingLiabilities)} still owed` };
    default:
      return null;
  }
}

export function ActivityFeed({ className }: { className?: string }) {
  const client = usePublicClient({ chainId: unichainSepolia.id });
  const [entries, setEntries] = useState<Entry[]>([]);
  const [status, setStatus] = useState<"loading" | "live" | "error">("loading");

  useEffect(() => {
    if (!client) return;
    let cancelled = false;
    let fromBlock: bigint | undefined;

    const fetchLogs = async () => {
      try {
        const latest = await client.getBlockNumber();
        const start = fromBlock ?? (latest > LOOKBACK_BLOCKS ? latest - LOOKBACK_BLOCKS : 0n);
        if (start > latest) return;

        const logs: DecodedLog[] = [];
        // Newest chunk first so recent events show even if older chunks fail.
        for (let to = latest; to >= start; to -= CHUNK) {
          const from = to - CHUNK + 1n > start ? to - CHUNK + 1n : start;
          const chunk = await client.getLogs({ address: ADDRESSES, events: EVENTS, fromBlock: from, toBlock: to });
          logs.push(...(chunk as DecodedLog[]));
          if (from === start) break;
        }

        const next: Entry[] = [];
        for (const log of logs) {
          const d = describe(log);
          if (!d) continue;
          next.push({
            ...d,
            key: `${log.transactionHash}-${log.logIndex}`,
            block: log.blockNumber ?? 0n,
            hash: log.transactionHash ?? undefined,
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
  }, [client]);

  const explorer = unichainSepolia.blockExplorers.default.url;

  return (
    <Panel
      className={className}
      title="Event tape"
      flush
      aside={
        <span className="inline-flex items-center gap-1.5 text-xs text-muted">
          <span className={cn("size-1.5 rounded-full", status === "live" ? "live-dot bg-active" : status === "error" ? "bg-lapsed" : "bg-faint")} />
          {status === "live" ? "Live" : status === "error" ? "Can't reach the network" : "Loading"}
        </span>
      }
    >
      {entries.length === 0 ? (
        <p className="p-4 text-sm text-muted sm:p-5">
          {status === "loading" ? "Loading recent events…" : "No coverage or reserve events in the last few hours. New ones appear here as they happen."}
        </p>
      ) : (
        <ol className="max-h-[26rem] overflow-y-auto">
          {entries.map((entry) => (
            <li key={entry.key} className="flex items-baseline gap-3 border-b border-line px-5 py-2.5 text-[0.8125rem] last:border-none">
              <span className="tnum w-20 shrink-0 text-[0.7rem] text-faint" title="Block number">#{entry.block.toString()}</span>
              <span className={cn("flex-1", entry.tone ?? "text-text")}>{entry.text}</span>
              {entry.hash ? (
                <a
                  href={`${explorer}/tx/${entry.hash}`}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="shrink-0 text-xs text-faint hover:text-text"
                  aria-label="View transaction"
                >
                  ↗
                </a>
              ) : null}
            </li>
          ))}
        </ol>
      )}
    </Panel>
  );
}
