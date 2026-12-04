"use client";

import { DemoControls } from "@/components/curated/demo-controls";
import { ActivityList, GuardNotice, SourceNote } from "@/components/curated/parts";
import { PriceScale } from "@/components/curated/price-scale";
import { ScenarioPanel } from "@/components/curated/scenario-panel";
import { PageHeader, Panel, Row, Stat } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { BPS, deviationBps, formatBpsPct, formatInt, formatSignedUsdc } from "@/lib/curated/math";
import type { NavBreakdown } from "@/lib/curated/types";
import { useOracle } from "@/lib/curated/useOracle";
import { useStrategy } from "@/lib/curated/useStrategy";
import { formatEth, formatUsdc } from "@/lib/protocol/format";
import { formatPrice, tickToPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

const RECENTRE_REASON = ["", "the price is outside the range", "the price stayed near an edge for the dwell time"] as const;

function NavComposition({ nav }: { nav: NavBreakdown }) {
  const parts = [
    { label: "LP position (incl. uncollected fees)", value: nav.positionValue, color: "bg-accent" },
    { label: "Idle USDC (buffer)", value: nav.idleUsdc, color: "bg-lavender" },
    { label: "Idle ETH", value: nav.idleEthValue, color: "bg-partial" },
    ...(nav.marginInTransit > 0n ? [{ label: "Margin in transit", value: nav.marginInTransit, color: "bg-active" }] : []),
  ];
  const sum = parts.reduce((s, p) => s + p.value, 0n);
  const pct = (v: bigint) => (sum > 0n ? Number((v * 10_000n) / sum) / 100 : 0);

  return (
    <div>
      <div className="flex h-3 w-full overflow-hidden rounded-full bg-line" role="img" aria-label="NAV composition">
        {parts.map((p) =>
          p.value > 0n ? (
            <div key={p.label} className={cn("h-full first:rounded-l-full last:rounded-r-full", p.color)} style={{ width: `${pct(p.value)}%` }} title={p.label} />
          ) : null,
        )}
      </div>
      <dl className="mt-4 divide-y divide-line border-t border-line">
        {parts.map((p) => (
          <div key={p.label} className="flex items-baseline justify-between gap-4 py-1.5">
            <dt className="flex items-center gap-2 text-[0.8125rem] text-muted">
              <span className={cn("size-2 shrink-0 rounded-full", p.color)} />
              {p.label}
            </dt>
            <dd className="tnum text-[0.78rem] text-text">
              {formatUsdc(p.value)} <span className="text-faint">· {pct(p.value).toFixed(1)}%</span>
            </dd>
          </div>
        ))}
        {nav.hedgeEquity !== 0n ? <Row label="Hedge equity (in NAV)" value={formatSignedUsdc(nav.hedgeEquity)} /> : null}
        {nav.accruedCosts > 0n ? <Row label="Accrued costs" value={`−${formatUsdc(nav.accruedCosts)}`} /> : null}
        <div className="flex items-baseline justify-between gap-4 py-2">
          <dt className="text-[0.8125rem] font-medium text-text">Total NAV</dt>
          <dd className="tnum text-[0.78rem] font-medium text-text">{formatUsdc(nav.total)}</dd>
        </div>
      </dl>
    </div>
  );
}

export function StrategyScreen() {
  const s = useStrategy();
  const o = useOracle();
  const guard = s.status === "guard";
  const pos = s.position;
  const dash = s.status === "loading" ? "…" : "—";
  const inRange = pos && o.poolTick !== undefined ? o.poolTick >= pos.tickLower && o.poolTick < pos.tickUpper : undefined;
  const dev = o.oraclePrice && o.poolPrice ? deviationBps(o.poolPrice, o.oraclePrice) : undefined;
  const bufferTarget = s.nav && s.bufferTargetBps !== undefined ? (s.nav.total * s.bufferTargetBps) / BPS : undefined;
  const fees = s.fees ? s.fees.flaggedFeesUsdc + s.fees.unflaggedFeesUsdc : undefined;

  const edge = (tick: number) => {
    const p = tickToPrice(tick);
    const rel = o.oraclePrice ? ((p - o.oraclePrice) / o.oraclePrice) * 100 : undefined;
    return `${formatPrice(p)}${rel !== undefined ? ` · ${rel >= 0 ? "+" : ""}${rel.toFixed(1)}%` : ""} · tick ${tick.toLocaleString("en-US")}`;
  };

  let policy: { label: string; tone: string; detail: string } = { label: "Reading…", tone: "text-faint", detail: "" };
  if (guard) policy = { label: "Paused by price guard", tone: "text-partial", detail: "The policy can't be read while the oracle and the pool disagree." };
  else if (s.recentre?.needed)
    policy = {
      label: "Out of range · keeper re-centres",
      tone: "text-lapsed",
      detail: `shouldRecentre() is true: ${RECENTRE_REASON[s.recentre.reason] ?? "policy condition met"}. The keeper removes the liquidity, swaps the imbalance on an external venue and re-adds it around the oracle price.`,
    };
  else if (s.recentre)
    policy = {
      label: "In range",
      tone: "text-active",
      detail: "shouldRecentre() is false: the pool price is inside the range, so the liquidity earns fees and nothing needs to move.",
    };

  return (
    <div className="space-y-6">
      <PageHeader
        title="Strategy"
        description="Where the vault's money is: one concentrated ETH / USDC range around the oracle price, a USDC buffer for redemptions, and a hedge kept outside NAV."
        actions={<SourceNote />}
      />

      <ScenarioPanel />

      {guard ? <GuardNotice what="NAV and the re-centre check aren't shown." /> : null}

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.2fr)]">
        {/* NAV */}
        <Panel title="NAV breakdown" aside={<span className="text-xs text-muted">Valued at the oracle price</span>}>
          <p className="readout text-[2.25rem]">{guard ? "Paused" : s.nav ? formatUsdc(s.nav.total) : dash}</p>
          <p className="mt-1.5 text-xs text-faint">nav().total · what the vault reports as totalAssets()</p>

          <div className="mt-5">
            {s.nav ? (
              <NavComposition nav={s.nav} />
            ) : (
              <p className="text-sm text-muted">{guard ? "The breakdown returns once the guard clears." : "Reading NAV…"}</p>
            )}
          </div>

          <div className="mt-5 rounded-xl border border-dashed border-line-strong px-4 py-3">
            <div className="flex items-baseline justify-between gap-3">
              <p className="text-[0.8125rem] text-muted">
                Hedge equity <span className="ml-1 rounded-md border border-line-strong px-1.5 py-0.5 text-[0.68rem] text-faint">not in NAV</span>
              </p>
              <p className="tnum text-[0.78rem]">{s.hedge ? formatSignedUsdc(s.hedge.equityUsdc) : "—"}</p>
            </div>
            <p className="mt-1.5 text-xs leading-relaxed text-faint">
              {s.hedge
                ? `Perp short of ${formatEth(-s.hedge.positionEth, 2)} ETH on the hedge venue, reported by the hedge keeper. Shown next to NAV, not added to it.`
                : "No hedge report is read in live mode yet."}
            </p>
          </div>
        </Panel>

        {/* Range */}
        <Panel
          title="Active range"
          aside={
            <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", policy.tone)}>
              <span className={cn("size-2 rounded-full", guard ? "bg-partial" : s.recentre?.needed ? "bg-lapsed" : s.recentre ? "bg-active" : "bg-faint")} />
              {policy.label}
            </span>
          }
        >
          {pos && pos.liquidity > 0n ? (
            <PriceScale tickLower={pos.tickLower} tickUpper={pos.tickUpper} poolTick={o.poolTick} oraclePrice={o.oraclePrice} target={s.targetRange} />
          ) : (
            <p className="text-sm text-muted">{s.status === "loading" ? "Reading the position…" : "No active position: idle capital waits for the keeper to deploy it."}</p>
          )}

          <p className="mt-4 text-sm leading-relaxed text-muted">{policy.detail}</p>

          <dl className="mt-4 divide-y divide-line border-t border-line">
            <Row label="Lower edge" value={pos ? edge(pos.tickLower) : dash} />
            <Row label="Upper edge" value={pos ? edge(pos.tickUpper) : dash} />
            <Row
              label="Pool price"
              value={
                o.poolPrice !== undefined
                  ? `${formatPrice(o.poolPrice)} · tick ${o.poolTick?.toLocaleString("en-US")}${inRange === false ? " · outside" : ""}`
                  : "…"
              }
            />
            <Row
              label="Oracle price"
              value={
                o.oraclePrice !== undefined
                  ? `${formatPrice(o.oraclePrice)}${dev !== undefined ? ` · pool ${dev >= 0 ? "+" : ""}${dev.toFixed(1)} bps` : ""}`
                  : "…"
              }
            />
            <Row
              label="Target range now"
              value={s.targetRange ? `${formatPrice(tickToPrice(s.targetRange.tickLower))} – ${formatPrice(tickToPrice(s.targetRange.tickUpper))}` : dash}
            />
            <Row label="Liquidity" value={pos ? formatInt(pos.liquidity) : dash} />
            {s.rangeConfig ? (
              <Row
                label="Policy"
                value={`−${formatBpsPct(s.rangeConfig.widthBelowBps, 1)} / +${formatBpsPct(s.rangeConfig.widthAboveBps, 1)} · guard ${formatBpsPct(s.rangeConfig.maxPoolOracleDeviationBps, 1)}`}
              />
            ) : null}
          </dl>
        </Panel>
      </div>

      <div className="grid grid-cols-2 gap-x-6 gap-y-5 rounded-2xl border border-line bg-panel p-5 lg:grid-cols-4">
        <Stat label="Idle buffer" value={guard ? "—" : s.nav ? formatUsdc(s.nav.idleUsdc) : dash} hint="Pays redemptions instantly" />
        <Stat
          label="Buffer target"
          value={bufferTarget !== undefined ? formatUsdc(bufferTarget) : dash}
          hint={s.bufferTargetBps !== undefined ? `${formatBpsPct(s.bufferTargetBps)} of NAV` : undefined}
        />
        <Stat
          label="Pool fees earned"
          value={fees !== undefined ? formatUsdc(fees) : "—"}
          hint={s.fees ? `${formatUsdc(s.fees.flaggedFeesUsdc)} of it from surcharged swaps` : "From the RiskEngine counters"}
          tone={fees !== undefined ? "text-active" : undefined}
        />
        <Stat label="Re-centre method" value={s.rangeConfig ? (s.rangeConfig.method === 0 ? "A" : "B") : dash} hint="Remove → swap externally → re-add" />
      </div>

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.6fr)_minmax(0,1fr)]">
        <ActivityList
          title="Strategy activity"
          entries={s.activity}
          status={s.activityStatus}
          empty="No deploys or re-centres in the last few hours."
        />
        {IS_FIXTURE ? <DemoControls className="self-start" showDeposits={false} /> : null}
      </div>
    </div>
  );
}
