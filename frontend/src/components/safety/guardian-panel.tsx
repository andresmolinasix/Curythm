"use client";

import { Panel } from "@/components/ui";
import { SET_BY_LABEL, SURCHARGE_MODE_LABEL, type SafetyState } from "@/lib/curated/safety-fixture";
import { cn } from "@/lib/utils";

/**
 * The Guardian's four independent flags (IGuardian.state, setBy) and the hook's surchargePaused. Unlike the NAV
 * guard these are set by the monitor or the guardian multisig, on slow signals (weeks of P&L, kept share).
 */
export function GuardianPanel({ state, className }: { state: SafetyState; className?: string }) {
  const g = state.guardian;
  const flags = [
    { name: "Surcharge mode", on: g.surchargeMode !== 0, value: SURCHARGE_MODE_LABEL[g.surchargeMode], by: g.setBy.surcharge, why: "kept share of flagged volume" },
    { name: "Fallback", on: g.fallbackActive, value: g.fallbackActive ? "Active · liquidity pulled" : "Inactive", by: g.setBy.fallback, why: "flagged markout and kept share" },
    { name: "Deposits paused", on: g.depositsPaused, value: g.depositsPaused ? "Paused" : "Accepting", by: g.setBy.deposits, why: "hedged P&L, 30-day rolling" },
    { name: "Exit mode", on: g.exitMode, value: g.exitMode ? "Exiting · withdrawals open" : "Off", by: g.setBy.exit, why: "hedged P&L, 90-day rolling" },
  ];

  return (
    <Panel className={className} title="Guardian flags" aside={<span className="font-mono text-[0.6875rem] text-faint">IGuardian.state()</span>} flush>
      <ul>
        {flags.map((f) => (
          <li key={f.name} className="flex items-center gap-3 border-b border-line px-5 py-3 last:border-none">
            <span className={cn("size-2 shrink-0 rounded-full", f.on ? "bg-partial" : "bg-active")} />
            <div className="min-w-0 flex-1">
              <p className="text-[0.8125rem] text-text">{f.name}</p>
              <p className="text-[0.6875rem] text-faint">Trips on {f.why}</p>
            </div>
            <div className="text-right">
              <p className={cn("text-[0.78rem]", f.on ? "text-partial" : "text-text")}>{f.value}</p>
              {f.on ? <p className="text-[0.6875rem] text-faint">set by {SET_BY_LABEL[f.by]}</p> : null}
            </div>
          </li>
        ))}
        <li className="flex items-center gap-3 px-5 py-3">
          <span className={cn("size-2 shrink-0 rounded-full", state.surchargePaused ? "bg-partial" : "bg-active")} />
          <div className="min-w-0 flex-1">
            <p className="text-[0.8125rem] text-text">Hook · surchargePaused</p>
            <p className="text-[0.6875rem] text-faint">Set when surcharge mode goes to off</p>
          </div>
          <p className={cn("text-[0.78rem]", state.surchargePaused ? "text-partial" : "text-text")}>{state.surchargePaused ? "Paused" : "Live"}</p>
        </li>
      </ul>
    </Panel>
  );
}
