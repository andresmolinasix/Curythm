"use client";

import { ArrowDown, ArrowUp } from "lucide-react";
import { type FlowParams, type FlowState, surchargedSide } from "@/lib/curated/flow-fixture";
import { useNow } from "@/lib/curated/useNow";
import { cn } from "@/lib/utils";
import { clock, pct, usd } from "@/lib/curated/format";

/**
 * The page's instrument (lavender feature card, like the pool instrument on the overview): the trigger's state,
 * a countdown while the surcharge window is open, and the fee each side pays right now
 * (TimeWindowTrigger: W, moveBps, k).
 */
export function SurchargeWindow({ state, params, className }: { state: FlowState; params: FlowParams; className?: string }) {
  const now = useNow() ?? state.t;
  const { lastMove } = state.oracle;
  const side = surchargedSide(state.oracle, state.t, params);
  // Open while block.timestamp − lastMove.timestamp ≤ W, i.e. until the start of second W + 1.
  const closesAt = lastMove.timestamp + params.windowS + 1;
  const remaining = side ? Math.max(0, closesAt - now) : 0;
  const open = side !== null && remaining > 0;
  const lit = open ? Math.min(params.windowS, Math.ceil(remaining)) : 0;
  const moveAge = lastMove.direction === 0 ? null : Math.max(0, Math.floor(now - lastMove.timestamp));
  const oracleAge = Math.max(0, state.t - state.oracle.timestamp);

  const status = params.surchargePaused
    ? { label: "Surcharge paused", tone: "text-partial", dot: "bg-partial" }
    : open
      ? { label: "Window open", tone: "text-accent-ink", dot: "live-dot bg-accent" }
      : { label: "Base fee on both sides", tone: "text-muted", dot: "bg-faint" };

  const sides = [
    { label: "Buy ETH", hint: "USDC → ETH", zeroForOne: false },
    { label: "Sell ETH", hint: "ETH → USDC", zeroForOne: true },
  ].map((s) => {
    const surcharged = open && side?.zeroForOne === s.zeroForOne;
    return { ...s, surcharged, feePips: surcharged ? params.baseFeePips * params.k : params.baseFeePips };
  });

  return (
    <section className={cn("on-light flex flex-col rounded-2xl p-5", className)}>
      <header className="flex items-center justify-between gap-3">
        <h2 className="text-sm font-semibold tracking-[-0.01em]">Surcharge window</h2>
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", status.tone)}>
          <span className={cn("size-1.5 rounded-full", status.dot)} />
          {status.label}
        </span>
      </header>

      <div className="mt-4 flex flex-wrap items-end justify-between gap-x-8 gap-y-4">
        <div>
          <p className="eyebrow">{open ? "Closes in" : "Next window"}</p>
          <p className={cn("readout mt-1.5 text-[2.75rem]", open ? "text-text" : "text-faint")}>
            {open ? (
              <>
                {remaining.toFixed(1)}
                <span className="ml-1 text-[1.25rem] text-muted">s</span>
              </>
            ) : (
              "Closed"
            )}
          </p>
        </div>

        <dl className="tnum flex flex-wrap gap-x-6 gap-y-3 text-[0.8125rem]">
          <div>
            <dt className="eyebrow">Last move</dt>
            <dd className="mt-1 flex items-center gap-1" title={lastMove.direction ? clock(lastMove.timestamp) : undefined}>
              <span className="relative inline-flex">
                {lastMove.direction > 0 ? <ArrowUp className="size-3.5 text-active" /> : lastMove.direction < 0 ? <ArrowDown className="size-3.5 text-lapsed" /> : null}
                {lastMove.direction !== 0 ? (
                  <span key={lastMove.timestamp} className="beat-ring absolute inset-0 rounded-full border border-pulse" aria-hidden />
                ) : null}
              </span>
              {lastMove.direction === 0 ? "none yet" : `${lastMove.direction > 0 ? "+" : "−"}${lastMove.sizeBps} bps · ${moveAge} s ago`}
            </dd>
          </div>
          <div>
            <dt className="eyebrow">Oracle price</dt>
            <dd className="mt-1">
              {usd(state.oracle.price, 2)}
              <span className={cn("ml-1", oracleAge > params.oracleAlertAge ? "text-partial" : "text-faint")}>· {oracleAge} s</span>
            </dd>
          </div>
        </dl>
      </div>

      {/* One segment per second of W; violet segments are the seconds left. */}
      <div className="mt-5 flex gap-1" role="img" aria-label={open ? `${lit} of ${params.windowS} seconds left` : "Window closed"}>
        {Array.from({ length: params.windowS }, (_, i) => (
          <span
            key={i}
            className={cn("h-2.5 flex-1 rounded-full transition-colors duration-300", i < lit ? "bg-accent" : "bg-line-strong")}
          />
        ))}
      </div>
      <div className="tnum mt-2 flex justify-between text-[0.6875rem] text-faint">
        <span>move</span>
        <span>W = {params.windowS} s</span>
      </div>

      <div className="mt-5 grid grid-cols-2 gap-3">
        {sides.map((s) => (
          <div
            key={s.label}
            className={cn(
              "rounded-xl p-3.5 transition-colors duration-300",
              s.surcharged ? "bg-accent text-on-accent shadow-[0_10px_30px_-12px_rgb(136_64_252/0.7)]" : "border border-line bg-panel",
            )}
          >
            <div className="flex items-baseline justify-between gap-2">
              <p className="text-[0.8125rem] font-medium">{s.label}</p>
              <p className={cn("text-[0.6875rem]", s.surcharged ? "text-on-accent/75" : "text-faint")}>{s.hint}</p>
            </div>
            <p className="readout mt-3 text-[1.625rem]">{pct(s.feePips)}</p>
            <p className={cn("mt-1 text-[0.6875rem]", s.surcharged ? "text-on-accent/80" : "text-muted")}>
              {s.surcharged ? `${params.k.toFixed(1)}× · chasing the move` : "1.0× · base fee"}
            </p>
          </div>
        ))}
      </div>

      <p className="mt-4 text-[0.75rem] leading-relaxed text-muted">
        {open
          ? `A ${lastMove.sizeBps} bps ${lastMove.direction > 0 ? "up" : "down"}-move: ${lastMove.direction > 0 ? "buying" : "selling"} ETH trades against a stale pool price, so it pays ${params.k.toFixed(1)}× until the window closes.`
          : `A one-second oracle move above ${params.moveBps} bps opens a ${params.windowS} s window. Swaps in the move's direction pay ${params.k.toFixed(1)}× the base fee of ${pct(params.baseFeePips)}.`}
      </p>
    </section>
  );
}
