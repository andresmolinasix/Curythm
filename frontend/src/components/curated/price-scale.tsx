import { priceToTick } from "@/lib/curated/math";
import { formatPrice, tickToPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

/**
 * The strategy's range on a price line, in the style of the reference
 * RangeStrip: the active range as a bar, the range the policy would centre on
 * now as a dashed outline, and two markers (pool price, oracle price).
 */
export function PriceScale({
  tickLower,
  tickUpper,
  poolTick,
  oraclePrice,
  target,
}: {
  tickLower: number;
  tickUpper: number;
  poolTick?: number;
  oraclePrice?: number;
  target?: { tickLower: number; tickUpper: number };
}) {
  const oracleTick = oraclePrice ? priceToTick(oraclePrice) : undefined;
  const points = [tickLower, tickUpper, poolTick, oracleTick, target?.tickLower, target?.tickUpper].filter(
    (t): t is number => t !== undefined,
  );
  const span = tickUpper - tickLower;
  const pad = span * 0.12;
  const min = Math.min(...points) - pad;
  const max = Math.max(...points) + pad;
  const pct = (tick: number) => ((tick - min) / (max - min)) * 100;

  const inRange = poolTick !== undefined && poolTick >= tickLower && poolTick < tickUpper;
  const sameAsTarget = target && target.tickLower === tickLower && target.tickUpper === tickUpper;

  return (
    <div>
      <div
        className="relative h-14"
        role="img"
        aria-label={`Active range ${formatPrice(tickToPrice(tickLower))} to ${formatPrice(tickToPrice(tickUpper))} USDC per ETH; pool price ${
          poolTick !== undefined ? formatPrice(tickToPrice(poolTick)) : "unknown"
        }; oracle price ${oraclePrice !== undefined ? formatPrice(oraclePrice) : "unknown"}`}
      >
        <div className="absolute inset-x-0 top-1/2 h-px -translate-y-1/2 bg-line-strong" />
        {target && !sameAsTarget ? (
          <div
            className="absolute top-1/2 h-6 -translate-y-1/2 rounded-full border border-dashed border-lavender/70"
            style={{ left: `${pct(target.tickLower)}%`, width: `${pct(target.tickUpper) - pct(target.tickLower)}%` }}
            title="Target range at the current oracle price"
          />
        ) : null}
        <div
          className={cn("absolute top-1/2 h-2.5 -translate-y-1/2 rounded-full opacity-80", inRange ? "bg-accent" : "bg-lapsed")}
          style={{ left: `${pct(tickLower)}%`, width: `${pct(tickUpper) - pct(tickLower)}%` }}
        />
        {oracleTick !== undefined ? (
          <div className="absolute inset-y-2 w-px -translate-x-1/2 bg-accent-ink" style={{ left: `${pct(oracleTick)}%` }}>
            <span className="absolute -bottom-0.5 left-1/2 size-1.5 -translate-x-1/2 rounded-full bg-accent-ink" />
          </div>
        ) : null}
        {poolTick !== undefined ? (
          <div className="absolute inset-y-2 w-0.5 -translate-x-1/2 rounded-full bg-pulse" style={{ left: `${pct(poolTick)}%` }}>
            <span className="absolute -top-0.5 left-1/2 size-2 -translate-x-1/2 rotate-45 rounded-[2px] bg-pulse" />
          </div>
        ) : null}
      </div>

      <div className="relative mt-1 h-4 tnum text-[0.7rem] text-faint">
        <span className="absolute -translate-x-1/2 whitespace-nowrap" style={{ left: `${pct(tickLower)}%` }} title={`Tick ${tickLower}`}>
          {formatPrice(tickToPrice(tickLower))}
        </span>
        <span className="absolute -translate-x-1/2 whitespace-nowrap" style={{ left: `${pct(tickUpper)}%` }} title={`Tick ${tickUpper}`}>
          {formatPrice(tickToPrice(tickUpper))}
        </span>
      </div>

      <ul className="mt-3 flex flex-wrap gap-x-4 gap-y-1.5 text-xs text-muted">
        <li className="inline-flex items-center gap-1.5">
          <span className={cn("h-1.5 w-4 rounded-full", inRange ? "bg-accent" : "bg-lapsed")} /> Active range
        </li>
        <li className="inline-flex items-center gap-1.5">
          <span className="size-2 rotate-45 rounded-[2px] bg-pulse" /> Pool {poolTick !== undefined ? formatPrice(tickToPrice(poolTick)) : "…"}
        </li>
        <li className="inline-flex items-center gap-1.5">
          <span className="size-1.5 rounded-full bg-accent-ink" /> Oracle {oraclePrice !== undefined ? formatPrice(oraclePrice) : "…"}
        </li>
        {target ? (
          <li className="inline-flex items-center gap-1.5">
            <span className="h-2.5 w-4 rounded-full border border-dashed border-lavender/70" />
            Target {sameAsTarget ? "(same as active)" : `${formatPrice(tickToPrice(target.tickLower))} – ${formatPrice(tickToPrice(target.tickUpper))}`}
          </li>
        ) : null}
      </ul>
    </div>
  );
}
