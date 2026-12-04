"use client";

import Link from "next/link";
import { AlertTriangle, Info } from "lucide-react";
import { ActivityList, GuardNotice, SourceNote } from "@/components/curated/parts";
import { Button, PageHeader, Panel, Row, Stat } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { formatAge, formatSignedEth, formatSignedUsdc } from "@/lib/curated/math";
import { useFixture } from "@/lib/curated/store";
import { useHedge } from "@/lib/curated/useRisk";
import { useStrategy } from "@/lib/curated/useStrategy";
import { formatEth, formatUsdc } from "@/lib/protocol/format";
import { cn } from "@/lib/utils";

const eth = (raw: bigint) => Number(raw) / 1e18;

/** Gap = Δ_book + hedge on a line, with the ±band shaded. */
function GapGauge({ gap, band }: { gap: bigint; band: bigint }) {
  const g = eth(gap);
  const b = eth(band);
  const span = Math.max(Math.abs(g), b, 0.05) * 1.35;
  const pct = (v: number) => ((v + span) / (2 * span)) * 100;
  const outside = Math.abs(g) > b;
  return (
    <div>
      <div
        className="relative h-14"
        role="img"
        aria-label={`Gap ${g.toFixed(3)} ETH against a band of plus or minus ${b.toFixed(3)} ETH${outside ? ": hedge needed" : ""}`}
      >
        <div className="absolute inset-x-0 top-1/2 h-px -translate-y-1/2 bg-line-strong" />
        <div
          className="absolute top-1/2 h-6 -translate-y-1/2 rounded-full border border-active/40 bg-active/15"
          style={{ left: `${pct(-b)}%`, width: `${pct(b) - pct(-b)}%` }}
          title="Band: no hedge trade needed inside it"
        />
        <span className="absolute inset-y-3 w-px bg-text/40" style={{ left: "50%" }} />
        <div className="absolute inset-y-1 w-0.5 -translate-x-1/2 rounded-full bg-pulse transition-[left] duration-500" style={{ left: `${pct(g)}%` }}>
          <span className="absolute -top-0.5 left-1/2 size-2 -translate-x-1/2 rotate-45 rounded-[2px] bg-pulse" />
        </div>
      </div>
      <div className="tnum relative mt-1 h-4 text-[0.7rem] text-faint">
        <span className="absolute -translate-x-1/2" style={{ left: `${pct(-b)}%` }}>
          −{b.toFixed(3)}
        </span>
        <span className="absolute -translate-x-1/2" style={{ left: "50%" }}>
          0
        </span>
        <span className="absolute -translate-x-1/2" style={{ left: `${pct(b)}%` }}>
          +{b.toFixed(3)}
        </span>
      </div>
      <ul className="mt-3 flex flex-wrap gap-x-4 gap-y-1.5 text-xs text-muted">
        <li className="inline-flex items-center gap-1.5">
          <span className="h-2.5 w-4 rounded-full border border-active/40 bg-active/15" /> Band ±{b.toFixed(3)} ETH
        </li>
        <li className="inline-flex items-center gap-1.5">
          <span className="size-2 rotate-45 rounded-[2px] bg-pulse" /> Gap {formatSignedEth(gap)} ETH
        </li>
      </ul>
    </div>
  );
}

export function HedgeScreen() {
  const h = useHedge();
  const s = useStrategy();
  const { world, dispatch } = useFixture();
  const dash = h.status === "loading" ? "…" : "—";
  const gap = h.deltaBook !== undefined && h.hedgePosition !== undefined ? h.deltaBook + h.hedgePosition : undefined;
  const absGap = gap !== undefined ? (gap < 0n ? -gap : gap) : undefined;
  const needed = absGap !== undefined && h.band !== undefined && absGap > h.band;
  const r = h.report;
  const stale = h.reportAgeSeconds !== undefined && h.maxReportAge !== undefined && h.reportAgeSeconds > Number(h.maxReportAge);
  const guard = s.status === "guard";

  return (
    <div className="space-y-6">
      <PageHeader
        title="Hedge"
        description="The range holds ETH, so the vault is long ETH. A perp short on the hedge venue offsets it. The RiskEngine tracks the uncovered part (the gap) and asks the hedge keeper to trade when it leaves the band."
        actions={<SourceNote />}
      />

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)]">
        <section
          className={cn("rise rounded-2xl p-5 sm:p-6", needed ? "surface border-partial/40" : "on-light")}
          aria-labelledby="gap"
          aria-live="polite"
        >
          <div className="flex items-center justify-between gap-3">
            <h2 id="gap" className="text-sm font-semibold tracking-[-0.01em]">
              Gap against the band
            </h2>
            {gap !== undefined && h.band !== undefined ? (
              <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", needed ? "text-partial" : "text-active")}>
                {needed ? <AlertTriangle className="size-3.5" /> : <span className="size-2 rounded-full bg-active" />}
                {needed ? "Hedge needed" : "Inside the band"}
              </span>
            ) : null}
          </div>
          <div className="mt-4 flex items-end gap-4">
            <p className={cn("readout text-[3rem]", needed && "text-partial")}>{gap !== undefined ? formatSignedEth(gap) : dash}</p>
            <p className="tnum pb-1.5 text-sm text-muted">ETH uncovered</p>
          </div>
          <div className="mt-5">{gap !== undefined && h.band !== undefined ? <GapGauge gap={gap} band={h.band} /> : null}</div>
          <div className="mt-5 grid grid-cols-3 gap-4 border-t border-line pt-4">
            <Stat label="Book delta" value={h.deltaBook !== undefined ? formatSignedEth(h.deltaBook) : dash} hint="ETH in the range + idle ETH" />
            <Stat label="Perp position" value={h.hedgePosition !== undefined ? formatSignedEth(h.hedgePosition) : dash} hint="Negative = short" />
            <Stat
              label="Band"
              value={h.band !== undefined ? `±${formatEth(h.band, 3)}` : dash}
              hint={h.bandPer10kWad !== undefined ? `${formatEth(h.bandPer10kWad, 2)} ETH per 10,000 USDC of range` : undefined}
            />
          </div>
          <p className="mt-4 text-sm leading-relaxed text-muted">
            Gap = book delta + perp position. {needed && gap !== undefined
              ? `It is outside the band, so the next swap raises a hedge intent; the keeper shorts ${formatEth(gap > 0n ? gap : -gap, 3)} ETH ${gap > 0n ? "more" : "less"}.`
              : "Inside the band the keeper leaves the hedge alone: trading every small move would cost more than it saves."}
          </p>
        </section>

        <div className="space-y-6">
          <Panel
            title="Latest hedge report"
            aside={
              r ? (
                <span className={cn("tnum inline-flex items-center gap-1.5 text-xs font-medium", stale ? "text-lapsed" : "text-active")}>
                  <span className={cn("size-2 rounded-full", stale ? "bg-lapsed" : "bg-active")} />
                  {stale ? "Stale" : "Fresh"} · nonce {r.nonce.toString()}
                </span>
              ) : null
            }
          >
            {r ? (
              <dl className="divide-y divide-line">
                <Row label="Perp position" value={`${formatSignedEth(r.position)} ETH`} />
                <Row label="Equity (margin + unrealized P&L)" value={formatSignedUsdc(r.equityUsdc)} />
                <Row label="Margin balance" value={formatUsdc(r.marginBalanceUsdc)} />
                <Row label="Funding paid (cumulative)" value={formatUsdc(r.fundingPaidUsdc)} />
                <Row label="Sent to / back from the venue" value={`${formatUsdc(r.cumulativeDepositsUsdc)} / ${formatUsdc(r.cumulativeWithdrawalsUsdc)}`} />
                <Row
                  label="Reported"
                  value={
                    <span className={cn(stale && "text-lapsed")}>
                      {h.reportAgeSeconds !== undefined ? `${formatAge(h.reportAgeSeconds)} ago` : "…"}
                      {h.maxReportAge !== undefined ? <span className="text-faint"> · stale after {formatAge(Number(h.maxReportAge))}</span> : null}
                    </span>
                  }
                />
              </dl>
            ) : (
              <p className="text-sm text-muted">{h.status === "loading" ? "Reading the reporter…" : "No hedge report yet: the vault is unhedged."}</p>
            )}
          </Panel>

          <Panel title="NAV and hedge equity">
            <div className="grid grid-cols-2 gap-4">
              <Stat label="Vault NAV" value={guard ? "Paused" : s.nav ? formatUsdc(s.nav.total) : "…"} hint="nav().total, at the oracle price" />
              <div className="rounded-xl border border-dashed border-line-strong px-3 py-2">
                <p className="text-[0.75rem] text-muted">Hedge equity</p>
                <p className="readout mt-1.5 text-[1.375rem]">{r ? formatSignedUsdc(r.equityUsdc) : "—"}</p>
                <p className="mt-1 text-[0.6875rem] font-medium text-partial">shown alongside, not added to NAV</p>
              </div>
            </div>
            <p className="mt-3 flex items-start gap-2 text-xs leading-relaxed text-faint">
              <Info className="mt-px size-3.5 shrink-0" />
              In this demo the margin on the venue is reported but not counted in NAV, so NAV and share prices only reflect the pool
              position and the buffer.
            </p>
          </Panel>
          {guard ? <GuardNotice what="NAV isn't shown; the hedge figures above are unaffected." /> : null}
        </div>
      </div>

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.6fr)_minmax(0,1fr)]">
        <ActivityList
          title="Hedge activity"
          entries={h.events}
          status={h.eventsStatus}
          empty="No hedge intents or reports in the last few hours."
        />
        <div className="space-y-6 self-start">
          <Panel title="Last hedge intent">
            {h.lastIntent ? (
              <>
                <p className="text-sm text-muted">
                  {h.lastIntent.label ? `${h.lastIntent.label} · ` : ""}from the {h.lastIntent.source === "hook" ? "hook, after a swap" : "strategy, right after a re-centre"}
                </p>
                <dl className="mt-3 divide-y divide-line border-t border-line">
                  <Row label="Book delta" value={`${formatSignedEth(h.lastIntent.intent.deltaBook)} ETH`} />
                  <Row label="Perp position" value={`${formatSignedEth(h.lastIntent.intent.hedgePosition)} ETH`} />
                  <Row label="Gap" value={`${formatSignedEth(h.lastIntent.intent.gap)} ETH`} />
                  <Row label="Band" value={`±${formatEth(h.lastIntent.intent.band, 3)} ETH`} />
                </dl>
              </>
            ) : (
              <p className="text-sm text-muted">No intent raised yet.</p>
            )}
            <p className="mt-3 text-xs leading-relaxed text-faint">
              The hook raises an intent after a swap when |gap| &gt; band; the strategy raises one after every re-centre. The hedge keeper
              trades on the venue and the reporter records the new position.
            </p>
          </Panel>
          {IS_FIXTURE ? (
            <Panel title="Replay the hedge steps">
              <div className="flex flex-wrap gap-2">
                {[
                  [5, "Step 5 · intent"],
                  [6, "Step 6 · hedged"],
                  [7, "Step 7 · re-centred"],
                ].map(([step, label]) => (
                  <Button
                    key={step}
                    size="sm"
                    variant={world.demoStep === step ? "primary" : "secondary"}
                    onClick={() => dispatch({ type: "replayTo", step: step as number, atMs: Date.now() })}
                  >
                    {label}
                  </Button>
                ))}
              </div>
              <p className="mt-2 text-xs leading-relaxed text-faint">
                Rebuilds the shared demo world up to that step of the run; every screen follows. More on the{" "}
                <Link href="/operator" className="text-accent-ink hover:underline">operator panel</Link>.
              </p>
            </Panel>
          ) : null}
        </div>
      </div>
    </div>
  );
}
