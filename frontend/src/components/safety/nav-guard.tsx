"use client";

import { ago } from "@/lib/curated/format";
import { guards, type SafetyParams, type SafetyState } from "@/lib/curated/safety-fixture";
import { cn } from "@/lib/utils";

/**
 * The page's instrument: whether the vault can price NAV right now, and the three automatic price-safety checks
 * behind StrategyManager.totalNav(). No role triggers these; they clear on their own when the oracle catches up.
 */
export function NavGuard({ state, params, className }: { state: SafetyState; params: SafetyParams; className?: string }) {
  const g = guards(state, params);
  const held = state.heldAttempt;
  const sinceStored = state.t - state.oracle.timestamp;
  const admitIn = held ? Math.max(0, Math.ceil((held.changeBps - params.maxChangeBps) / params.recoveryRateBps) - sinceStored) : 0;
  const failing = [g.stale, g.held, g.deviates].filter(Boolean).length;
  const ageScale = params.maxOracleAge * 1.2;

  const why = g.navOk
    ? "NAV is priced at the oracle price, so deposits and withdrawals run at NAV ± the 10 bps haircut."
    : g.held
      ? "The oracle held an update larger than its bound allows. Until it's accepted the stored price can be wrong, so NAV isn't priced."
      : g.stale
        ? `The oracle price is older than ${params.maxOracleAge} s, so NAV isn't priced.`
        : "The pool has moved too far from the oracle price, so NAV-priced deposits and withdrawals wait for it to come back.";

  return (
    <section className={cn("on-light flex flex-col rounded-2xl p-5", className)}>
      <header className="flex items-center justify-between gap-3">
        <h2 className="text-sm font-semibold tracking-[-0.01em]">NAV guard</h2>
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", g.navOk ? "text-active" : "text-lapsed")}>
          <span className={cn("size-1.5 rounded-full", g.navOk ? "bg-active" : "live-dot bg-lapsed")} />
          {g.navOk ? "All checks pass" : `${failing} check${failing === 1 ? "" : "s"} failing`}
        </span>
      </header>

      <div className="mt-4 flex flex-wrap items-end justify-between gap-x-8 gap-y-4">
        <div className="min-w-0 flex-1">
          <p className="eyebrow">Deposits and withdrawals</p>
          <p className={cn("readout mt-1.5 text-[2.75rem]", g.navOk ? "text-text" : "text-lapsed")}>{g.navOk ? "Open" : "Paused"}</p>
        </div>
        <dl className="tnum flex gap-x-6 text-[0.8125rem]">
          <Figure label="Deposits" open={g.depositsOpen} note={depositNote(g, state)} />
          <Figure label="Withdrawals" open={g.withdrawalsOpen} note={g.navOk ? "NAV − 10 bps" : "NAV guard"} />
          <Figure label="Swaps" open note={g.surchargeLive ? "surcharge live" : "base fee"} />
        </dl>
      </div>

      <p className="mt-3 max-w-xl text-[0.75rem] leading-relaxed text-muted">
        {why}
        {g.navError ? <span className="mt-1 block font-mono text-[0.6875rem] text-lapsed">totalNav() reverts {g.navError}()</span> : null}
      </p>

      <div className="mt-5 divide-y divide-line rounded-xl border border-line bg-panel">
        <CheckRow
          label="Oracle price age"
          hint={state.updatersOnline ? "time since the last accepted update" : "updaters offline"}
          ok={!g.stale}
          warn={g.alerting}
          value={ago(g.age)}
          limit={`alert ${params.oracleAlertAge} s · stale ${params.maxOracleAge} s`}
          fill={g.age / ageScale}
          zones={[
            { from: params.oracleAlertAge / ageScale, to: params.maxOracleAge / ageScale, tone: "bg-partial/35" },
            { from: params.maxOracleAge / ageScale, to: 1, tone: "bg-lapsed/35" },
          ]}
        />
        <CheckRow
          label="Held update"
          hint={g.held ? `the bound admits it in ~${ago(admitIn)}` : "a move past the bound is held, not reverted"}
          ok={!g.held}
          value={g.held && held ? `${Math.round(held.changeBps)} bps` : "none"}
          limit={g.held && held ? `bound now ${Math.round(held.allowedBps)} bps` : `bound ${params.maxChangeBps} bps + ${params.recoveryRateBps}/s`}
          fill={g.held && held ? held.allowedBps / held.changeBps : 0}
          fillTone="bg-accent"
        />
        <CheckRow
          label="Pool vs oracle"
          hint="distance between the pool price and the oracle"
          ok={!g.deviates}
          value={`${g.deviationBps.toFixed(1)} bps`}
          limit={`max ${params.maxPoolOracleDeviationBps} bps`}
          fill={g.deviationBps / (params.maxPoolOracleDeviationBps * 2)}
          zones={[{ from: 0.5, to: 1, tone: "bg-lapsed/35" }]}
        />
      </div>
    </section>
  );
}

function depositNote(g: ReturnType<typeof guards>, s: SafetyState) {
  if (!g.navOk) return "NAV guard";
  if (s.guardian.exitMode) return "exit mode";
  if (s.guardian.depositsPaused) return "guardian";
  return "NAV + 10 bps";
}

function Figure({ label, open, note }: { label: string; open: boolean; note: string }) {
  return (
    <div>
      <dt className="eyebrow">{label}</dt>
      <dd className={cn("mt-1 inline-flex items-center gap-1.5 font-medium", open ? "text-text" : "text-lapsed")}>
        <span className={cn("size-1.5 rounded-full", open ? "bg-active" : "bg-lapsed")} />
        {open ? "Open" : "Paused"}
      </dd>
      <dd className="text-[0.6875rem] text-faint">{note}</dd>
    </div>
  );
}

/**
 * One check: name and status on the left, value against its limit on the right, a thin bar below.
 * `fill` and zone bounds are fractions of the bar (0–1); zones tint the part of the track past a limit.
 */
function CheckRow({
  label,
  hint,
  ok,
  warn,
  value,
  limit,
  fill,
  fillTone,
  zones = [],
}: {
  label: string;
  hint: string;
  ok: boolean;
  warn?: boolean;
  value: string;
  limit: string;
  fill: number;
  fillTone?: string;
  zones?: { from: number; to: number; tone: string }[];
}) {
  const pct = (f: number) => `${Math.min(1, Math.max(0, f)) * 100}%`;
  const state = !ok ? "bad" : warn ? "warn" : "ok";
  return (
    <div className="px-4 py-3.5">
      <div className="flex items-start justify-between gap-4">
        <div className="min-w-0">
          <p className="inline-flex items-center gap-2 text-[0.8125rem] font-medium text-text">
            <span className={cn("size-1.5 shrink-0 rounded-full", { ok: "bg-active", warn: "bg-partial", bad: "bg-lapsed" }[state])} />
            {label}
          </p>
          <p className="truncate pl-3.5 text-[0.6875rem] text-faint">{hint}</p>
        </div>
        <div className="shrink-0 text-right">
          <p className={cn("tnum text-[0.875rem]", { ok: "text-text", warn: "text-partial", bad: "text-lapsed" }[state])}>{value}</p>
          <p className="tnum text-[0.6875rem] text-faint">{limit}</p>
        </div>
      </div>
      <div className="relative mt-2.5 ml-3.5 h-1.5 overflow-hidden rounded-full bg-line-strong">
        {zones.map((z) => (
          <span key={z.from} className={cn("absolute inset-y-0", z.tone)} style={{ left: pct(z.from), width: `calc(${pct(z.to)} - ${pct(z.from)})` }} />
        ))}
        <span
          className={cn(
            "absolute inset-y-0 left-0 rounded-full transition-[width] duration-500",
            fillTone ?? { ok: "bg-accent", warn: "bg-partial", bad: "bg-lapsed" }[state],
          )}
          style={{ width: pct(fill) }}
        />
      </div>
    </div>
  );
}
