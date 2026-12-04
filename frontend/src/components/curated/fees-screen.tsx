"use client";

import Link from "next/link";
import { Timer, Zap } from "lucide-react";
import { SourceNote } from "@/components/curated/parts";
import { PageHeader, Panel, Row, Stat } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import {
  BASE_FEE_PIPS,
  FEE_REASON,
  MAX_FEE_PIPS,
  MAX_ORACLE_AGE_S,
  WAD,
  feeReasonText,
  formatMultiplier,
  formatPips,
} from "@/lib/curated/math";
import { baseFeeOn } from "@/lib/curated/store";
import type { ActivityEntry, LastMove, SwapClassified } from "@/lib/curated/types";
import { useFeeQuote } from "@/lib/curated/useFeeQuote";
import { useOracle } from "@/lib/curated/useOracle";
import { useFees } from "@/lib/curated/useRisk";
import { formatEth, formatUsdc } from "@/lib/protocol/format";
import { cn } from "@/lib/utils";

type SwapEntry = ActivityEntry & { event: SwapClassified & { kind: "SwapClassified" } };

const moveLabel = (m: LastMove) => `${m.direction > 0n ? "+" : m.direction < 0n ? "−" : ""}${m.sizeBps.toString()} bps`;

/** Fee pips per swap, oldest first: bars against the base fee (0.30%) and the cap (0.60%). */
function FeeChart({ swaps }: { swaps: SwapEntry[] }) {
  const top = MAX_FEE_PIPS * 1.1;
  const y = (pips: number) => `${(pips / top) * 100}%`;
  return (
    <div>
      <div className="relative h-44 pl-12" role="img" aria-label={`Fee per swap for the last ${swaps.length} swaps`}>
        {[
          { pips: MAX_FEE_PIPS, label: "0.60% cap" },
          { pips: BASE_FEE_PIPS, label: "0.30% base" },
        ].map((g) => (
          <div key={g.pips} className="absolute inset-x-0 border-t border-dashed border-line-strong" style={{ bottom: y(g.pips) }}>
            <span className="tnum absolute -top-2 left-0 text-[0.65rem] text-faint">{g.label}</span>
          </div>
        ))}
        <div className="absolute inset-x-0 bottom-0 border-t border-line-strong" />
        <div className="absolute inset-y-0 left-12 right-0 flex items-end gap-1.5 px-1">
          {swaps.map((s) => (
            <div key={s.key} className="flex h-full min-w-0 max-w-10 flex-1 flex-col justify-end" title={`${s.label ?? `#${s.block}`} · ${formatPips(s.event.feePips)}${s.event.flagged ? " · surcharged" : ""}`}>
              <div
                className={cn("w-full rounded-t-md transition-[height] duration-500", s.event.flagged ? "bg-partial" : s.event.reason === FEE_REASON.BASE ? "bg-accent/70" : "bg-suspended")}
                style={{ height: y(s.event.feePips) }}
              />
            </div>
          ))}
        </div>
      </div>
      <div className="tnum mt-1.5 flex gap-1.5 overflow-hidden pl-[3.25rem] pr-1 text-[0.62rem] text-faint">
        {swaps.map((s) => (
          <span key={s.key} className="min-w-0 max-w-10 flex-1 truncate text-center">
            {s.label?.replace("Step ", "S") ?? `#${s.block.toString().slice(-4)}`}
          </span>
        ))}
      </div>
      <ul className="mt-3 flex flex-wrap gap-x-4 gap-y-1.5 text-xs text-muted">
        <li className="inline-flex items-center gap-1.5">
          <span className="h-2.5 w-2.5 rounded-sm bg-partial" /> Surcharged
        </li>
        <li className="inline-flex items-center gap-1.5">
          <span className="h-2.5 w-2.5 rounded-sm bg-accent/70" /> Base fee
        </li>
        <li className="inline-flex items-center gap-1.5">
          <span className="h-2.5 w-2.5 rounded-sm bg-suspended" /> Base fee (fail-open or guardian)
        </li>
      </ul>
    </div>
  );
}

function SwapLine({ entry }: { entry: SwapEntry }) {
  const e = entry.event;
  const buy = !e.zeroForOne;
  const paid = buy ? formatUsdc(-e.amount1) : `${formatEth(-e.amount0)} ETH`;
  const got = buy ? `${formatEth(e.amount0)} ETH` : formatUsdc(e.amount1);
  return (
    <li className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 border-b border-line px-5 py-3 text-[0.8125rem] last:border-none md:grid-cols-[4rem_minmax(0,1.3fr)_4.5rem_3.5rem_minmax(0,1.4fr)_auto]">
      <span className="tnum hidden text-[0.7rem] text-faint md:block" title={entry.label ? "Step of the demo run" : "Block number"}>
        {entry.label ?? `#${entry.block.toString()}`}
      </span>
      <span className="min-w-0">
        <span className="font-medium">{buy ? "Buy ETH" : "Sell ETH"}</span>
        <span className="tnum ml-2 text-muted">
          {paid} → {got}
        </span>
      </span>
      <span className="tnum text-right md:text-left">
        {e.feePips.toLocaleString("en-US")} <span className="text-faint">pips</span>
      </span>
      <span className="tnum hidden text-muted md:block">{formatMultiplier(e.multiplierWad)}</span>
      <span className="col-span-2 text-xs text-muted md:col-span-1">{feeReasonText(e.reason)}</span>
      <span
        className={cn(
          "col-span-2 inline-flex w-fit items-center gap-1.5 justify-self-start rounded-full border border-current/25 bg-current/[0.06] px-2 py-0.5 text-xs font-medium md:col-span-1 md:justify-self-end",
          e.flagged ? "text-partial" : "text-muted",
        )}
      >
        <span className={cn("size-1.5 rounded-full", e.flagged ? "bg-partial" : "bg-suspended")} />
        {e.flagged ? "Flagged" : "Normal"}
      </span>
    </li>
  );
}

export function FeesScreen() {
  const f = useFees();
  const o = useOracle();
  const buy = useFeeQuote(false, -1n);
  const risk = f.risk;
  const dash = f.status === "loading" ? "…" : "—";

  const swaps = f.swaps as SwapEntry[];
  const chronological = [...swaps].reverse().slice(-24);
  const flaggedShare = risk && risk.swapCount > 0n ? Number((risk.flaggedSwapCount * 10_000n) / risk.swapCount) / 100 : undefined;
  const volume = risk ? risk.flaggedVolumeUsdc + risk.unflaggedVolumeUsdc : 0n;
  const volumeShare = risk && volume > 0n ? Number((risk.flaggedVolumeUsdc * 10_000n) / volume) / 100 : undefined;
  const extra = risk ? risk.flaggedFeesUsdc - baseFeeOn(risk.flaggedVolumeUsdc) : undefined;

  const win = f.trigger ? Number(f.trigger.window) : 12;
  const moveBps = f.trigger ? f.trigger.moveBps.toString() : "5";
  const k = f.trigger?.kWad ?? 2n * WAD;
  const cap = f.hook?.maxMultiplierWad;
  const kApplied = cap !== undefined && cap < k ? cap : k;
  const base = f.hook?.baseFee ?? BASE_FEE_PIPS;
  const surchargedPips = Number((BigInt(base) * kApplied) / WAD);
  const stale = (o.ageSeconds ?? 0) > MAX_ORACLE_AGE_S;
  const left = buy.secondsLeft;
  const move = buy.lastMove;

  let ruleState: { label: string; tone: string } = { label: "Surcharge on", tone: "text-active" };
  if (f.surchargePaused) ruleState = { label: "Switched off by the guardian", tone: "text-partial" };
  else if (stale) ruleState = { label: "Base fee: oracle stale", tone: "text-lapsed" };
  else if (left > 0) ruleState = { label: `Window open · ${left} s`, tone: "text-partial" };

  return (
    <div className="space-y-6">
      <PageHeader
        title="Fees and toxic flow"
        description="Who pays the surcharge and what it earns the vault. Right after a signed oracle move, swaps in the move's direction are usually arbitrage against stale pool prices; the hook charges them more, and the extra stays with the LPs."
        actions={<SourceNote />}
      />

      <div className="grid grid-cols-2 gap-x-6 gap-y-5 rounded-2xl border border-line bg-panel p-5 lg:grid-cols-5">
        <Stat label="Swaps" value={risk ? risk.swapCount.toString() : dash} hint={risk ? `${formatUsdc(volume, 0)} volume` : "riskState().swapCount"} />
        <Stat
          label="Flagged swaps"
          value={risk ? `${risk.flaggedSwapCount.toString()} · ${flaggedShare !== undefined ? `${flaggedShare.toFixed(0)}%` : "—"}`: dash}
          hint={volumeShare !== undefined ? `${volumeShare.toFixed(1)}% of volume` : "Share of all swaps"}
          tone={risk && risk.flaggedSwapCount > 0n ? "text-partial" : undefined}
        />
        <Stat label="LP fees · flagged swaps" value={risk ? formatUsdc(risk.flaggedFeesUsdc) : dash} hint={risk ? `on ${formatUsdc(risk.flaggedVolumeUsdc, 0)} volume` : undefined} />
        <Stat label="LP fees · normal swaps" value={risk ? formatUsdc(risk.unflaggedFeesUsdc) : dash} hint={risk ? `on ${formatUsdc(risk.unflaggedVolumeUsdc, 0)} volume` : undefined} />
        <Stat
          label="Extra from surcharges"
          value={extra !== undefined ? formatUsdc(extra) : dash}
          hint="Flagged fees − what the base fee would have charged on the same volume"
          tone={extra !== undefined && extra > 0n ? "text-active" : undefined}
        />
      </div>

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.2fr)]">
        <section className={cn("rise rounded-2xl p-5 sm:p-6", left > 0 && !f.surchargePaused && !stale ? "surface border-partial/40" : "on-light")} aria-labelledby="rule">
          <div className="flex items-center justify-between gap-3">
            <h2 id="rule" className="text-sm font-semibold tracking-[-0.01em]">
              The surcharge rule
            </h2>
            <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", ruleState.tone)}>
              {left > 0 && !f.surchargePaused && !stale ? <Zap className="size-3.5" /> : <span className="size-2 rounded-full bg-current" />}
              {ruleState.label}
            </span>
          </div>
          <p className="mt-4 text-[0.95rem] leading-relaxed">
            For <span className="tnum font-semibold">{win} s</span> after the oracle records a move larger than{" "}
            <span className="tnum font-semibold">{moveBps} bps</span>, a swap in the same direction pays{" "}
            <span className="tnum font-semibold">{formatMultiplier(kApplied)}</span> the base fee:{" "}
            <span className="tnum font-semibold">{formatPips(surchargedPips)}</span> instead of{" "}
            <span className="tnum font-semibold">{formatPips(base)}</span>. After an up-move, buying ETH is surcharged; after a down-move, selling ETH.
            Every other swap pays the base fee.
          </p>
          <p className="mt-3 text-sm leading-relaxed text-muted">
            The hook never blocks a swap: if the oracle is older than {MAX_ORACLE_AGE_S} s or unreadable, or the guardian switches
            the surcharge off, it charges the base fee.
          </p>
          <dl className="mt-4 divide-y divide-line border-t border-line">
            <Row label="Trigger (TimeWindowTrigger)" value={`window ${win} s · move > ${moveBps} bps · k ${formatMultiplier(k)}`} />
            <Row label="Hook cap (maxMultiplierWad)" value={cap !== undefined ? formatMultiplier(cap) : "…"} />
            <Row label="Last oracle move" value={move && move.direction !== 0n ? `${moveLabel(move)} · ${buy.moveAgeSeconds ?? "…"} s ago` : "None recorded"} />
          </dl>
          <div className="mt-4">
            <div className="mb-1.5 flex items-center justify-between text-xs text-muted">
              <span className="inline-flex items-center gap-1.5">
                <Timer className="size-3.5" /> Surcharge window
              </span>
              <span className={cn("tnum", left > 0 ? "text-partial" : "text-faint")}>{left > 0 ? `closes in ${left} s` : "closed"}</span>
            </div>
            <div className="relative h-2 overflow-hidden rounded-full bg-line" role="meter" aria-label="Seconds left in the surcharge window" aria-valuemin={0} aria-valuemax={win} aria-valuenow={left}>
              <div className="h-full rounded-full bg-partial/80 transition-[width] duration-200" style={{ width: `${(left / win) * 100}%` }} />
            </div>
            <p className="mt-2 text-xs text-faint">
              Replay a move on the <Link href="/swap" className="text-accent-ink hover:underline">Swap</Link> page or push one from the{" "}
              <Link href="/operator" className="text-accent-ink hover:underline">operator panel</Link>.
            </p>
          </div>
        </section>

        <Panel title="Fee per swap" aside={<span className="text-xs text-muted">pips · oldest → newest</span>}>
          {chronological.length > 0 ? (
            <FeeChart swaps={chronological} />
          ) : (
            <p className="text-sm text-muted">{f.swapsStatus === "loading" ? "Loading swaps…" : "No swaps yet."}</p>
          )}
        </Panel>
      </div>

      <Panel
        title="Swap classifications"
        flush
        aside={
          <span className="inline-flex items-center gap-1.5 text-xs text-muted">
            <span className={cn("size-1.5 rounded-full", f.swapsStatus === "live" ? "live-dot bg-active" : f.swapsStatus === "error" ? "bg-lapsed" : "bg-faint")} />
            {IS_FIXTURE ? "Demo run · SwapClassified" : f.swapsStatus === "live" ? "Live · SwapClassified" : f.swapsStatus === "error" ? "Can't reach the network" : "Loading"}
          </span>
        }
      >
        <div className="tnum hidden grid-cols-[4rem_minmax(0,1.3fr)_4.5rem_3.5rem_minmax(0,1.4fr)_auto] gap-x-4 border-b border-line px-5 py-2 text-[0.68rem] text-faint md:grid">
          <span>When</span>
          <span>Swap</span>
          <span>Fee</span>
          <span>k</span>
          <span>Why</span>
          <span className="text-right">Class</span>
        </div>
        {swaps.length === 0 ? (
          <p className="p-4 text-sm text-muted sm:p-5">{f.swapsStatus === "loading" ? "Loading recent swaps…" : "No swaps in the last few hours."}</p>
        ) : (
          <ol className="max-h-[28rem] overflow-y-auto">
            {swaps.map((entry) => (
              <SwapLine key={entry.key} entry={entry} />
            ))}
          </ol>
        )}
      </Panel>
    </div>
  );
}
