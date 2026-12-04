"use client";

import { Panel } from "@/components/ui";
import { usd, usdSigned } from "@/lib/curated/format";
import type { NavBreakdown } from "@/lib/curated/hedge-fixture";
import { cn } from "@/lib/utils";

/**
 * StrategyManager.nav(): every part valued at the oracle price. Hedge equity is one of the parts: the perp's
 * gains offset the LP position's losses inside the same number (ARCHITECTURE §9).
 */
export function NavPanel({ nav, deposits, className }: { nav: NavBreakdown; deposits: number; className?: string }) {
  const parts = [
    { label: "LP position", value: nav.positionValue, swatch: "bg-accent" },
    { label: "Idle USDC · buffer", value: nav.idleUsdc, swatch: "bg-lavender" },
    { label: "Hedge equity", value: nav.hedgeEquity, swatch: "bg-accent-ink/60", hedge: true },
  ];
  const positive = parts.reduce((a, p) => a + Math.max(0, p.value), 0);
  const change = nav.total - deposits;

  return (
    <Panel className={className} title="NAV" aside={<span className="font-mono text-[0.6875rem] text-faint">StrategyManager.nav()</span>}>
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <p className="eyebrow">Total · at the oracle price</p>
          <p className="readout mt-1.5 text-[1.75rem] text-text">{usd(nav.total, 2)}</p>
        </div>
        <p className="tnum text-right text-[0.75rem] text-muted">
          vs {usd(deposits)} deposited
          <span className={cn("block text-[0.8125rem]", change >= 0 ? "text-active" : "text-lapsed")}>{usdSigned(change)}</span>
        </p>
      </div>

      <div className="mt-5 flex h-2.5 gap-0.5" role="img" aria-label="NAV composition">
        {parts.map((p) =>
          p.value > 0 ? (
            <span
              key={p.label}
              className={cn("h-full rounded-full transition-[width] duration-500", p.swatch)}
              style={{ width: `${(p.value / positive) * 100}%` }}
            />
          ) : null,
        )}
      </div>

      <dl className="mt-4">
        {parts.map((p) => (
          <div key={p.label} className="flex items-baseline justify-between gap-4 py-1.5">
            <dt className="inline-flex items-center gap-2 text-[0.8125rem] text-muted">
              <span className={cn("size-2 rounded-[2px]", p.swatch)} />
              {p.label}
              {p.hedge ? (
                <span className="rounded-full border border-pulse/40 bg-pulse/10 px-2 py-0.5 text-[0.65rem] font-medium text-pulse">
                  keeper-reported
                </span>
              ) : null}
            </dt>
            <dd className="tnum text-[0.8125rem] text-text">{usd(p.value, 2)}</dd>
          </div>
        ))}
        <div className="flex items-baseline justify-between gap-4 py-1.5">
          <dt className="pl-4 text-[0.8125rem] text-muted">Margin in transit</dt>
          <dd className="tnum text-[0.8125rem] text-text">{usd(nav.marginInTransit, 2)}</dd>
        </div>
        <div className="flex items-baseline justify-between gap-4 py-1.5">
          <dt className="pl-4 text-[0.8125rem] text-muted">Accrued costs</dt>
          <dd className="tnum text-[0.8125rem] text-text">−{usd(nav.accruedCosts, 2)}</dd>
        </div>
        <div className="mt-1 flex items-baseline justify-between gap-4 border-t border-line pt-2.5">
          <dt className="text-[0.8125rem] font-medium text-text">NAV</dt>
          <dd className="tnum text-[0.8125rem] font-medium text-text">{usd(nav.total, 2)}</dd>
        </div>
      </dl>
    </Panel>
  );
}
