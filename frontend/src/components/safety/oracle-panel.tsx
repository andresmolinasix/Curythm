"use client";

import { Panel } from "@/components/ui";
import { ago, clock, usd } from "@/lib/curated/format";
import { guards, type SafetyParams, type SafetyState } from "@/lib/curated/safety-fixture";
import { cn } from "@/lib/utils";

/** oracle.read(), quorum and the update rules; the pool price beside it. */
export function OraclePanel({ state, params, className }: { state: SafetyState; params: SafetyParams; className?: string }) {
  const g = guards(state, params);
  return (
    <Panel
      className={className}
      title="Oracle"
      aside={
        <span className={cn("inline-flex items-center gap-1.5 text-xs", state.updatersOnline ? "text-muted" : "text-lapsed")}>
          <span className={cn("size-1.5 rounded-full", state.updatersOnline ? "live-dot bg-active" : "bg-lapsed")} />
          {state.updatersOnline ? `${params.quorum}-of-${params.signers} signers online` : "Updaters offline"}
        </span>
      }
    >
      <div className="grid grid-cols-2 gap-x-6 gap-y-4">
        <div>
          <p className="eyebrow">Oracle price · read()</p>
          <p className="readout mt-1.5 text-[1.5rem] text-lavender">{usd(state.oracle.price, 2)}</p>
          <p className="tnum mt-1 text-[0.6875rem] text-faint">
            {clock(state.oracle.timestamp)} · {ago(g.age)} old
          </p>
        </div>
        <div>
          <p className="eyebrow">Pool price</p>
          <p className="readout mt-1.5 text-[1.5rem] text-text">{usd(state.pool, 2)}</p>
          <p className={cn("tnum mt-1 text-[0.6875rem]", g.deviates ? "text-lapsed" : "text-faint")}>
            {g.deviationBps.toFixed(1)} bps from the oracle
          </p>
        </div>
      </div>

      <dl className="mt-5 border-t border-line pt-3 text-[0.8125rem]">
        <Line label="Quorum" value={`${params.quorum} of ${params.signers} signatures (majority)`} />
        <Line label="Pushed on" value={`move > ${params.moveBps} bps · drift > ${params.deviationPushBps} bps · every ${params.heartbeatS} s`} />
        <Line label="Per-update bound" value={`${params.maxChangeBps} bps + ${params.recoveryRateBps} bps per second since the last update`} />
        <Line label="Alert · stale" value={`${params.oracleAlertAge} s · ${params.maxOracleAge} s`} />
        <Line label="Max update age" value={`${params.maxUpdateAge} s`} />
        <Line label="Pool–oracle bound" value={`${params.maxPoolOracleDeviationBps} bps (demo value, set in E1)`} />
      </dl>
    </Panel>
  );
}

function Line({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex items-baseline justify-between gap-4 py-1.5">
      <dt className="shrink-0 text-muted">{label}</dt>
      <dd className="tnum text-right text-[0.78rem] text-text">{value}</dd>
    </div>
  );
}
