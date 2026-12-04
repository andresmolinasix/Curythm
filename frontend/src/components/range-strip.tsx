import { formatPrice, tickToPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

/**
 * The position's tick range drawn on a line, with the pool's current tick
 * marked. The covered range takes the colour of its coverage state.
 */
export function RangeStrip({
  tickLower,
  tickUpper,
  currentTick,
  barClass,
}: {
  tickLower: number;
  tickUpper: number;
  currentTick?: number;
  barClass: string;
}) {
  const span = tickUpper - tickLower;
  const pad = span * 0.08;
  const min = Math.min(tickLower, currentTick ?? tickLower) - pad;
  const max = Math.max(tickUpper, currentTick ?? tickUpper) + pad;
  const pct = (tick: number) => ((tick - min) / (max - min)) * 100;

  const inRange = currentTick !== undefined && currentTick >= tickLower && currentTick < tickUpper;
  const nearEdge =
    inRange && Math.min(currentTick - tickLower, tickUpper - currentTick) / span < 0.05;

  return (
    <div>
      <div className="mb-2 flex items-center justify-between text-xs">
        <span className="eyebrow">Price range</span>
        {currentTick === undefined ? (
          <span className="text-faint">Loading pool price…</span>
        ) : (
          <span className={cn(inRange ? (nearEdge ? "text-partial" : "text-active") : "text-lapsed")}>
            {inRange ? (nearEdge ? "In range · near the edge" : "In range") : "Out of range"}
          </span>
        )}
      </div>

      <div className="relative h-9" role="img" aria-label={`Range from tick ${tickLower} to ${tickUpper}, current tick ${currentTick ?? "unknown"}`}>
        <div className="absolute inset-x-0 top-1/2 h-px -translate-y-1/2 bg-line-strong" />
        <div
          className={cn("absolute top-1/2 h-2.5 -translate-y-1/2 rounded-full opacity-70", barClass)}
          style={{ left: `${pct(tickLower)}%`, width: `${pct(tickUpper) - pct(tickLower)}%` }}
        />
        {currentTick !== undefined ? (
          <div className="absolute inset-y-0 w-0.5 -translate-x-1/2 rounded-full bg-pulse" style={{ left: `${pct(currentTick)}%` }}>
            <span className="absolute -top-0.5 left-1/2 size-2 -translate-x-1/2 rotate-45 rounded-[2px] bg-pulse" />
          </div>
        ) : null}
      </div>

      <div className="tnum mt-1 flex justify-between text-[0.7rem] text-faint">
        <span title={`Tick ${tickLower}`}>{formatPrice(tickToPrice(tickLower))}</span>
        {currentTick !== undefined ? (
          <span className="text-muted" title={`Tick ${currentTick}`}>
            now {formatPrice(tickToPrice(currentTick))}
          </span>
        ) : null}
        <span title={`Tick ${tickUpper}`}>{formatPrice(tickToPrice(tickUpper))}</span>
      </div>
    </div>
  );
}
