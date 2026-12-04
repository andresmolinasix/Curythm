"use client";

import { ago, eth } from "@/lib/curated/format";
import type { HedgeState } from "@/lib/curated/hedge-fixture";
import { useNow } from "@/lib/curated/useNow";
import { cn } from "@/lib/utils";

/**
 * The page's instrument: the uncovered Δ (gap = Δ_book + hedge) on a scale centred on zero, with the band
 * shaded. Inside the band nothing happens; outside it the hook raises a hedge intent and the keeper rebalances.
 */
export function GapGauge({ state, band, className }: { state: HedgeState; band: number; className?: string }) {
  const now = useNow() ?? state.t;
  const gap = state.deltaBook + state.hedgePosition;
  const outside = Math.abs(gap) > band;
  const pending = state.pending;

  // Scale: at least ±2 bands, wider if the gap runs past that.
  const half = Math.max(band * 2, Math.abs(gap) * 1.25);
  const x = (v: number) => `${((v + half) / (2 * half)) * 100}%`;

  const status = pending
    ? { label: "Intent raised · keeper rebalancing", tone: "text-partial", dot: "live-dot bg-partial" }
    : outside
      ? { label: "Outside the band", tone: "text-partial", dot: "bg-partial" }
      : { label: "Within the band", tone: "text-active", dot: "bg-active" };

  return (
    <section className={cn("on-light flex flex-col rounded-2xl p-5", className)}>
      <header className="flex items-center justify-between gap-3">
        <h2 className="text-sm font-semibold tracking-[-0.01em]">Hedge gap</h2>
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", status.tone)}>
          <span className={cn("size-1.5 rounded-full", status.dot)} />
          {status.label}
        </span>
      </header>

      <div className="mt-4 flex flex-wrap items-end justify-between gap-x-8 gap-y-4">
        <div>
          <p className="eyebrow">Uncovered Δ · gap</p>
          <p className="readout mt-1.5 text-[2.75rem] text-text">
            {eth(gap, 3, true).replace(" ETH", "")}
            <span className="ml-1.5 text-[1.25rem] text-muted">ETH</span>
          </p>
        </div>
        <dl className="tnum flex flex-wrap gap-x-6 gap-y-3 text-[0.8125rem]">
          <div>
            <dt className="eyebrow">Δ_book</dt>
            <dd className="mt-1">{eth(state.deltaBook, 3, true)}</dd>
          </div>
          <div>
            <dt className="eyebrow">Hedge · perp</dt>
            <dd className="mt-1">{eth(state.hedgePosition, 2, true)}</dd>
          </div>
          <div>
            <dt className="eyebrow">Band</dt>
            <dd className="mt-1">± {eth(band, 2)}</dd>
          </div>
        </dl>
      </div>

      {/* The gauge: band shaded, zero marked, the gap as the live marker. */}
      <div
        className="relative mt-6 h-12"
        role="img"
        aria-label={`Gap ${eth(gap, 3, true)}, band plus or minus ${eth(band, 2)}. ${outside ? "Outside" : "Inside"} the band.`}
      >
        <div className="absolute inset-x-0 top-1/2 h-1.5 -translate-y-1/2 rounded-full bg-line-strong" />
        <div
          className="absolute top-1/2 h-5 -translate-y-1/2 rounded-md border border-accent/50 bg-accent/20 transition-[left,width] duration-500"
          style={{ left: x(-band), width: `calc(${x(band)} - ${x(-band)})` }}
        />
        <div className="absolute top-1/2 h-7 w-px -translate-y-1/2 bg-text/40" style={{ left: x(0) }} />
        <div className="absolute top-1/2 -translate-x-1/2 -translate-y-1/2 transition-[left] duration-500 ease-out" style={{ left: x(gap) }}>
          <span className={cn("block size-4 rounded-full border-2 border-panel", outside ? "bg-partial" : "bg-accent")} />
          <span key={state.lastSwap} className="beat-ring absolute inset-0 rounded-full border border-pulse" aria-hidden />
        </div>
      </div>
      <div className="tnum mt-1 grid grid-cols-3 text-[0.6875rem] text-faint">
        <span>{eth(-half, 2)} · short-heavy</span>
        <span className="text-center">0 · fully hedged</span>
        <span className="text-right">long-heavy · {eth(half, 2, true)}</span>
      </div>

      <p className="tnum mt-5 rounded-xl border border-line bg-panel px-3.5 py-2.5 text-[0.78rem] text-muted">
        <span className="text-text">{eth(state.deltaBook, 3, true)}</span> Δ_book <span className="mx-1">+</span>
        <span className="text-text">{eth(state.hedgePosition, 2, true)}</span> hedge <span className="mx-1">=</span>
        <span className={cn("font-medium", outside ? "text-partial" : "text-text")}>{eth(gap, 3, true)}</span> gap
      </p>

      <p className="mt-4 text-[0.75rem] leading-relaxed text-muted">
        {pending
          ? `The gap left the band ${ago(now - pending.since)} ago. The keeper is trading the perp back to −Δ_book, then posts a signed report.`
          : `The LP position's ETH exposure (Δ_book) moves with every swap; the short perp offsets it. While |gap| stays under the band (0.5 ETH per $10K of capital) the keeper does nothing.`}
      </p>
    </section>
  );
}
