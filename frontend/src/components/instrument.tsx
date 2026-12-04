"use client";

import { DepthBars } from "@/components/depth-bars";
import { NEW_POSITION_TICK_LOWER, NEW_POSITION_TICK_UPPER } from "@/lib/protocol/addresses";
import { formatPrice, tickToPrice } from "@/lib/protocol/poolMath";
import { usePoolState } from "@/lib/protocol/usePoolState";
import { useMarketDepth } from "@/lib/protocol/useLiveOption";
import { cn } from "@/lib/utils";

const compact = new Intl.NumberFormat("en-US", { notation: "compact", maximumFractionDigits: 1 });

/** How far the price would have to move to reach `edge`: a % for small moves, a multiple for large ones. */
function edgeDistance(price: number, edge: number) {
  const ratio = edge / price;
  if (!Number.isFinite(ratio) || ratio <= 0) return "—";
  if (ratio >= 10) return `×${compact.format(ratio)}`;
  if (ratio <= 0.1) return `÷${compact.format(1 / ratio)}`;
  const pct = (ratio - 1) * 100;
  return `${pct >= 0 ? "+" : "−"}${Math.abs(pct).toFixed(Math.abs(pct) < 1 ? 2 : 1)}%`;
}

/**
 * The pool instrument: the live price as a large readout, how far it sits
 * from each edge of the covered range, and the depth across price.
 */
export function Instrument({ className }: { className?: string }) {
  const { tick, price, updatedAt } = usePoolState();
  const depth = useMarketDepth();

  const lower = NEW_POSITION_TICK_LOWER;
  const upper = NEW_POSITION_TICK_UPPER;
  const span = upper - lower;
  const min = Math.min(lower, tick ?? lower) - span * 0.06;
  const max = Math.max(upper, tick ?? upper) + span * 0.06;

  const inRange = tick !== undefined && tick >= lower && tick < upper;
  const nearEdge = inRange && Math.min(tick - lower, upper - tick) / span < 0.05;
  const status =
    tick === undefined
      ? { label: "Reading pool", tone: "text-faint", dot: "bg-faint" }
      : !inRange
        ? { label: "Outside covered range", tone: "text-lapsed", dot: "bg-lapsed" }
        : nearEdge
          ? { label: "In range · near the edge", tone: "text-partial", dot: "bg-partial" }
          : { label: "In covered range", tone: "text-active", dot: "bg-active" };

  return (
    <section className={cn("on-light flex flex-col rounded-2xl p-5", className)}>
      <header className="flex items-center justify-between gap-3">
        <h2 className="text-sm font-semibold tracking-[-0.01em]">ETH / USDC pool</h2>
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", status.tone)}>
          <span className={cn("size-1.5 rounded-full", status.dot)} />
          {status.label}
        </span>
      </header>

      <div className="mt-4 flex flex-wrap items-end justify-between gap-x-8 gap-y-3">
        <div>
          <p className="eyebrow">Price · USDC per ETH</p>
          <p className="readout mt-1.5 text-[1.75rem] text-text">
            {price !== undefined ? formatPrice(price) : <span className="text-faint">…</span>}
          </p>
        </div>
        <dl className="tnum flex gap-x-6 text-[0.8125rem]">
          <Figure label="Tick" value={tick ?? "…"} />
          <Figure label="To lower" value={price !== undefined ? edgeDistance(price, tickToPrice(lower)) : "…"} />
          <Figure label="To upper" value={price !== undefined ? edgeDistance(price, tickToPrice(upper)) : "…"} />
        </dl>
      </div>

      <div
        className="mt-5"
        role="img"
        aria-label={`Pool depth across price. Covered range ${formatPrice(tickToPrice(lower))} to ${formatPrice(tickToPrice(upper))} USDC per ETH. Price ${price !== undefined ? formatPrice(price) : "loading"}.`}
      >
        <DepthBars min={min} max={max} bands={depth.data?.bands} zone={{ lower, upper }} tick={tick} beatKey={updatedAt} />
      </div>

      <div className="tnum mt-2 flex items-center justify-between gap-4 text-[0.6875rem] text-faint">
        <span>{formatPrice(tickToPrice(lower))}</span>
        <span className="inline-flex items-center gap-1.5">
          <span className="size-2 rounded-[2px] bg-accent/45" /> Covered range · height = depth
        </span>
        <span>{formatPrice(tickToPrice(upper))}</span>
      </div>
    </section>
  );
}

function Figure({ label, value }: { label: string; value: React.ReactNode }) {
  return (
    <div>
      <dt className="eyebrow">{label}</dt>
      <dd className="mt-1 text-text">{value}</dd>
    </div>
  );
}
