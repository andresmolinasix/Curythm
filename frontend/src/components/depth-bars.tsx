"use client";

import type { DepthBand } from "@/lib/protocol/depth";
import { cn } from "@/lib/utils";

/**
 * The pool's depth across price as a slim step chart. Each step is a band of
 * constant liquidity, so the shape is exact rather than sampled: flat
 * liquidity reads as a flat block, uneven liquidity as steps. The part inside
 * `zone` (the covered range, or the band sizing the option) is tinted violet;
 * the live price is a hairline that sends out a ring on each new read.
 */
export function DepthBars({
  min,
  max,
  bands,
  zone,
  tick,
  beatKey,
  className,
}: {
  min: number;
  max: number;
  bands?: DepthBand[];
  zone: { lower: number; upper: number };
  tick?: number;
  beatKey?: number;
  className?: string;
}) {
  const span = max - min || 1;
  const x = (t: number) => ((Math.min(Math.max(t, min), max) - min) / span) * 100;

  // Cut the visible bands at the zone edges so each piece is either in or out.
  const pieces: { lower: number; upper: number; liquidity: bigint; inZone: boolean }[] = [];
  for (const b of bands ?? []) {
    const cuts = [Math.max(b.lower, min), zone.lower, zone.upper, Math.min(b.upper, max)]
      .filter((c) => c >= Math.max(b.lower, min) && c <= Math.min(b.upper, max))
      .sort((a, c) => a - c);
    for (let i = 0; i < cuts.length - 1; i++) {
      if (cuts[i + 1] <= cuts[i]) continue;
      pieces.push({ lower: cuts[i], upper: cuts[i + 1], liquidity: b.liquidity, inZone: cuts[i] >= zone.lower && cuts[i + 1] <= zone.upper });
    }
  }
  const peak = pieces.reduce((m, p) => (p.liquidity > m ? p.liquidity : m), 0n);
  const height = (l: bigint) => (l === 0n || peak === 0n ? 0 : 25 + (Number((l * 1000n) / peak) / 1000) * 75);

  return (
    <div className={cn("relative h-11", className)}>
      <svg viewBox="0 0 100 100" preserveAspectRatio="none" className="absolute inset-0 size-full overflow-visible" aria-hidden>
        {/* Baseline */}
        <line x1="0" x2="100" y1="100" y2="100" className="stroke-line-strong" strokeWidth="1" vectorEffect="non-scaling-stroke" />

        {/* Zone outline: visible even before depth loads */}
        <rect
          x={x(zone.lower)}
          width={Math.max(x(zone.upper) - x(zone.lower), 0)}
          y="0"
          height="100"
          className="fill-accent/[0.06] transition-[x,width] duration-700"
        />

        {bands === undefined ? (
          <rect x="0" width="100" y="70" height="30" className="animate-pulse fill-line" />
        ) : (
          pieces.map((p, i) => {
            const h = height(p.liquidity);
            return h > 0 ? (
              <rect
                key={i}
                x={x(p.lower)}
                width={x(p.upper) - x(p.lower)}
                y={100 - h}
                height={h}
                className={cn("transition-[y,height] duration-700", p.inZone ? "fill-accent/45" : "fill-muted/20")}
              />
            ) : null;
          })
        )}

        {/* Zone edges */}
        {(["lower", "upper"] as const).map((side) => (
          <line key={side} x1={x(zone[side])} x2={x(zone[side])} y1="0" y2="100" className="stroke-accent" strokeWidth="1" vectorEffect="non-scaling-stroke" />
        ))}
      </svg>

      {/* Live price */}
      {tick !== undefined ? (
        <div className="absolute -inset-y-1 w-0 transition-[left] duration-700" style={{ left: `${x(tick)}%` }}>
          <span className="absolute inset-y-0 -left-px w-0.5 rounded-full bg-pulse" />
          <span className="absolute -top-1 left-0 size-2 -translate-x-1/2 rounded-full bg-pulse" />
          <span key={beatKey} aria-hidden className="beat-ring absolute -left-2 -top-3 size-4 rounded-full border border-pulse" />
        </div>
      ) : null}
    </div>
  );
}
