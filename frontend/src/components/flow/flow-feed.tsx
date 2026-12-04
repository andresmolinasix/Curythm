"use client";

import { ArrowDown, ArrowUp } from "lucide-react";
import { Panel } from "@/components/ui";
import { FEE_REASON, FEE_REASON_LABEL, type FlowEvent } from "@/lib/curated/flow-fixture";
import { cn } from "@/lib/utils";
import { clock, pct, usd } from "@/lib/curated/format";

/** The hook's SwapClassified events, with the oracle's PriceUpdated moves interleaved. Newest first. */
export function FlowFeed({ feed, className }: { feed: FlowEvent[]; className?: string }) {
  return (
    <Panel
      className={className}
      title="Classified swaps"
      flush
      aside={
        <span className="inline-flex items-center gap-1.5 text-xs text-muted">
          <span className="live-dot size-1.5 rounded-full bg-active" /> Live
        </span>
      }
    >
      {feed.length === 0 ? (
        <p className="p-5 text-sm text-muted">No swaps yet.</p>
      ) : (
        <ol className="max-h-[38rem] overflow-y-auto">
          {feed.map((e) => (e.kind === "price" ? <MoveRow key={e.id} e={e} /> : <SwapRow key={e.id} e={e} />))}
        </ol>
      )}
    </Panel>
  );
}

function MoveRow({ e }: { e: Extract<FlowEvent, { kind: "price" }> }) {
  if (e.reason !== "signal") {
    // Deviation and heartbeat pushes refresh the price only; lastMove is carried unchanged.
    return (
      <li className="flex items-center gap-3 border-b border-line px-5 py-2 text-[0.75rem] text-faint">
        <span className="tnum w-14 shrink-0 text-[0.7rem]">{clock(e.t)}</span>
        <span className="flex-1">
          Oracle push · {e.reason === "deviation" ? "price moved > 10 bps" : "heartbeat"}
        </span>
        <span className="tnum shrink-0">{usd(e.price, 2)}</span>
      </li>
    );
  }
  const up = e.lastMove.direction > 0;
  return (
    <li className="flex items-center gap-3 border-b border-line bg-accent/[0.08] px-5 py-2.5 text-[0.78rem]">
      <span className="tnum w-14 shrink-0 text-[0.7rem] text-faint">{clock(e.t)}</span>
      {up ? <ArrowUp className="size-3.5 shrink-0 text-active" /> : <ArrowDown className="size-3.5 shrink-0 text-lapsed" />}
      <span className="flex-1 text-text">
        Oracle signal {`${up ? "+" : "−"}${e.lastMove.sizeBps} bps`} to <span className="tnum">{usd(e.price, 2)}</span>
      </span>
      <span className="shrink-0 rounded-full border border-pulse/40 bg-pulse/10 px-2 py-0.5 text-[0.68rem] font-medium text-pulse">
        Window opens · {up ? "buys" : "sells"} surcharged
      </span>
    </li>
  );
}

function SwapRow({ e }: { e: Extract<FlowEvent, { kind: "swap" }> }) {
  const fallback = e.reason !== FEE_REASON.BASE && e.reason !== FEE_REASON.SURCHARGED;
  return (
    <li className="flex items-center gap-3 border-b border-line px-5 py-2 text-[0.78rem] last:border-none">
      <span className="tnum w-14 shrink-0 text-[0.7rem] text-faint">{clock(e.t)}</span>
      <span className={cn("w-10 shrink-0 text-[0.72rem] font-medium", e.zeroForOne ? "text-lapsed" : "text-active")}>
        {e.zeroForOne ? "Sell" : "Buy"}
      </span>
      <span className="tnum min-w-0 flex-1 truncate text-muted">
        <span className="text-text">{e.amountEth.toFixed(3)} ETH</span>
        <span className="hidden 2xl:inline"> · {usd(e.amountUsdc)}</span>
      </span>
      <span className={cn("tnum w-12 shrink-0 text-right", e.flagged ? "text-accent-ink" : "text-text")}>{pct(e.feePips)}</span>
      <span
        className={cn(
          "hidden w-36 shrink-0 truncate rounded-full px-2 py-0.5 text-center text-[0.6875rem] sm:inline",
          e.flagged ? "bg-accent/15 text-accent-ink" : fallback ? "bg-partial/10 text-partial" : "bg-raised text-muted",
        )}
        title={`Multiplier ${e.multiplier.toFixed(1)}× · oracle ${e.oracleAge} s old`}
      >
        {e.flagged ? `${e.multiplier.toFixed(1)}× · ` : ""}
        {FEE_REASON_LABEL[e.reason]}
      </span>
      <span className="tnum hidden w-16 shrink-0 whitespace-nowrap text-right text-[0.7rem] text-faint md:inline" title="Oracle age at the swap">
        {e.oracleAge} s old
      </span>
    </li>
  );
}
