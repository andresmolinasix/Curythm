"use client";

import { Panel, Stat } from "@/components/ui";
import { ago, eth, usd, usdSigned } from "@/lib/curated/format";
import type { HedgeParams, HedgeReport } from "@/lib/curated/hedge-fixture";
import { useNow } from "@/lib/curated/useNow";
import { cn } from "@/lib/utils";

/** HedgeReporter.latest(): the perp on the venue as last reported on-chain (signed, bounded). */
export function PerpPanel({ report, params, className }: { report: HedgeReport; params: HedgeParams; className?: string }) {
  const now = useNow() ?? report.timestamp;
  const age = Math.max(0, now - report.timestamp);
  const stale = age > params.maxReportAge;
  const pnl = report.equityUsdc - report.marginBalanceUsdc;
  const side = report.position < 0 ? "Short" : report.position > 0 ? "Long" : "Flat";

  return (
    <Panel
      className={className}
      title="Perp hedge"
      aside={
        <span className={cn("inline-flex items-center gap-1.5 text-xs", stale ? "text-lapsed" : "text-muted")}>
          <span className={cn("size-1.5 rounded-full", stale ? "bg-lapsed" : "bg-active")} />
          {stale ? "Report stale · NAV paused" : `Reported ${ago(age)} ago`}
        </span>
      }
    >
      <div className="grid grid-cols-2 gap-x-6 gap-y-5">
        <Stat label="Position" value={`${side} ${eth(Math.abs(report.position), 2).replace(" ETH", "")}`} hint="ETH perp on the venue" />
        <Stat label="Equity" value={usd(report.equityUsdc, 2)} hint="margin + unrealized P&L · in NAV" tone="text-lavender" />
      </div>
      <dl className="mt-5 border-t border-line pt-3">
        <Line label="Margin balance" value={usd(report.marginBalanceUsdc, 2)} />
        <Line label="Unrealized P&L" value={usdSigned(pnl)} tone={pnl >= 0 ? "text-active" : "text-lapsed"} />
        <Line label="Funding paid" value={usd(report.fundingPaidUsdc, 2)} />
        <Line label="Sent to venue · returned" value={`${usd(report.cumulativeDepositsUsdc)} · ${usd(report.cumulativeWithdrawalsUsdc)}`} />
        <Line label="Report nonce" value={`#${report.nonce}`} />
      </dl>
      <p className="mt-3 text-[0.6875rem] leading-relaxed text-faint">
        Margin is vault capital on the venue. If a report is older than {ago(params.maxReportAge)}, hedge equity can&apos;t be priced and
        deposits and withdrawals wait.
      </p>
    </Panel>
  );
}

function Line({ label, value, tone }: { label: string; value: string; tone?: string }) {
  return (
    <div className="flex items-baseline justify-between gap-4 py-1.5">
      <dt className="text-[0.8125rem] text-muted">{label}</dt>
      <dd className={cn("tnum text-[0.8125rem] text-text", tone)}>{value}</dd>
    </div>
  );
}
