"use client";

import { Panel, Stat } from "@/components/ui";
import type { FlowParams, RiskState } from "@/lib/curated/flow-fixture";
import { cn } from "@/lib/utils";
import { share, usd } from "@/lib/curated/format";

/**
 * RiskEngine.riskState by class: flagged (surcharged) against unflagged swaps, their volume and the LP fees each
 * class paid. The surcharge is the part of the flagged fees above what those swaps would have paid at 1×.
 */
export function FeeClasses({ risk, params, className }: { risk: RiskState; params: FlowParams; className?: string }) {
  const fees = risk.flaggedFeesUsdc + risk.unflaggedFeesUsdc;
  const volume = risk.flaggedVolumeUsdc + risk.unflaggedVolumeUsdc;
  const surcharge = risk.flaggedFeesUsdc * (1 - 1 / params.k);

  return (
    <Panel className={className} title="Fees by class" aside={<span className="font-mono text-[0.6875rem] text-faint">RiskEngine.riskState</span>}>
      <div className="grid grid-cols-2 gap-x-6 gap-y-5 sm:grid-cols-4">
        <Stat label="Swaps" value={risk.swapCount.toLocaleString("en-US")} hint={`${risk.flaggedSwapCount.toLocaleString("en-US")} flagged · ${share(risk.flaggedSwapCount, risk.swapCount)}`} />
        <Stat label="LP fees" value={usd(fees)} hint={`on ${usd(volume)} traded`} />
        <Stat label="From flagged swaps" value={usd(risk.flaggedFeesUsdc)} hint={`${share(risk.flaggedFeesUsdc, fees)} of fees`} tone="text-accent-ink" />
        <Stat label="Surcharge earned" value={usd(surcharge)} hint="above 1.0× on flagged flow" tone="text-lavender" />
      </div>

      <div className="mt-6 space-y-3.5">
        <ShareBar label="Volume" flagged={risk.flaggedVolumeUsdc} unflagged={risk.unflaggedVolumeUsdc} />
        <ShareBar label="Fees" flagged={risk.flaggedFeesUsdc} unflagged={risk.unflaggedFeesUsdc} />
        <div className="flex gap-4 text-[0.6875rem] text-faint">
          <span className="inline-flex items-center gap-1.5">
            <span className="size-2 rounded-[2px] bg-accent" /> Flagged · surcharged
          </span>
          <span className="inline-flex items-center gap-1.5">
            <span className="size-2 rounded-[2px] bg-line-strong" /> Unflagged · base fee
          </span>
        </div>
      </div>

      <dl className="mt-5 grid grid-cols-3 gap-4 border-t border-line pt-4">
        <Health label="Oracle age alerts" value={risk.oracleAlertCount} hint={`older than ${params.oracleAlertAge} s`} warn />
        <Health label="Stale · base fee" value={risk.oracleStaleCount} hint={`older than ${params.maxOracleAge} s`} warn />
        <Health label="Fail-open" value={risk.failOpenCount} hint="a call-out failed" warn />
      </dl>
    </Panel>
  );
}

function ShareBar({ label, flagged, unflagged }: { label: string; flagged: number; unflagged: number }) {
  const total = flagged + unflagged;
  const f = total > 0 ? (flagged / total) * 100 : 0;
  return (
    <div>
      <div className="tnum mb-1.5 flex items-baseline justify-between text-[0.75rem]">
        <span className="eyebrow">{label}</span>
        <span className="text-faint">
          <span className="text-accent-ink">{usd(flagged)}</span> · {usd(unflagged)}
        </span>
      </div>
      <div className="flex h-2 gap-0.5" role="img" aria-label={`${label}: ${f.toFixed(1)}% flagged`}>
        <span className="h-full rounded-full bg-accent transition-[width] duration-500" style={{ width: `${f}%` }} />
        <span className="h-full flex-1 rounded-full bg-line-strong" />
      </div>
    </div>
  );
}

function Health({ label, value, hint, warn }: { label: string; value: number; hint: string; warn?: boolean }) {
  return (
    <div>
      <dt className="eyebrow">{label}</dt>
      <dd className={cn("tnum mt-1 text-[0.875rem]", warn && value > 0 ? "text-partial" : "text-text")}>{value.toLocaleString("en-US")}</dd>
      <dd className="text-[0.6875rem] text-faint">{hint}</dd>
    </div>
  );
}
