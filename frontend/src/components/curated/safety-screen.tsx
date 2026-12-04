"use client";

import { CheckCircle2, PauseCircle, ShieldAlert } from "lucide-react";
import { DemoControls } from "@/components/curated/demo-controls";
import { ActivityList, SourceNote } from "@/components/curated/parts";
import { Button, PageHeader, Panel, Row } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import {
  MAX_ORACLE_AGE_S,
  NAV_GUARD_DEVIATION_BPS,
  ORACLE_ALERT_AGE_S,
  POOL_ORACLE_ALERT_BPS,
  SET_BY,
  SURCHARGE_MODE,
  WAD,
  deviationBps,
  formatAge,
} from "@/lib/curated/math";
import { useFixture } from "@/lib/curated/store";
import { useFeeQuote } from "@/lib/curated/useFeeQuote";
import { useSafety } from "@/lib/curated/useRisk";
import { useStrategy } from "@/lib/curated/useStrategy";
import { parseEther } from "viem";
import { formatPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

const SET_BY_TEXT = ["—", "Monitor bot", "Guardian multisig"] as const;
const MODE_TEXT = ["Normal (k up to ×2.0)", "Reduced (k capped)", "Off (base fee only)"] as const;

/** A value on a scale with two thresholds (alert, hard limit), in the style of the buffer meter. */
function ThresholdMeter({
  value,
  alert,
  limit,
  max,
  unit,
  alertLabel,
  limitLabel,
  label,
}: {
  value: number;
  alert: number;
  limit: number;
  max: number;
  unit: string;
  alertLabel: string;
  limitLabel: string;
  label: string;
}) {
  const pct = (v: number) => `${Math.min(Math.max(v / max, 0), 1) * 100}%`;
  const tone = value > limit ? "bg-lapsed" : value > alert ? "bg-partial" : "bg-active";
  return (
    <div>
      <div className="relative h-2 rounded-full bg-line" role="meter" aria-label={label} aria-valuemin={0} aria-valuemax={max} aria-valuenow={Math.round(value)}>
        <div className={cn("h-full rounded-full transition-[width] duration-300", tone)} style={{ width: pct(value) }} />
        <span className="absolute -inset-y-1 w-px bg-partial" style={{ left: pct(alert) }} title={alertLabel} />
        <span className="absolute -inset-y-1 w-px bg-lapsed" style={{ left: pct(limit) }} title={limitLabel} />
      </div>
      <div className="tnum relative mt-1.5 h-4 text-[0.65rem] text-faint">
        <span className="absolute -translate-x-1/2 whitespace-nowrap" style={{ left: pct(alert) }}>
          {alert} {unit} · {alertLabel}
        </span>
        <span className="absolute -translate-x-full whitespace-nowrap pl-2" style={{ left: pct(limit) }}>
          {limit} {unit} · {limitLabel}
        </span>
      </div>
    </div>
  );
}

function Flag({ label, on, by, detail }: { label: string; on: boolean | undefined; by?: number; detail: string }) {
  return (
    <li className="flex items-start justify-between gap-4 py-2.5">
      <div className="min-w-0">
        <p className="text-[0.8125rem] text-text">{label}</p>
        <p className="mt-0.5 text-xs text-faint">{detail}</p>
      </div>
      <div className="shrink-0 text-right">
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", on === undefined ? "text-faint" : on ? "text-partial" : "text-active")}>
          <span className={cn("size-2 rounded-full", on === undefined ? "bg-faint" : on ? "bg-partial" : "bg-active")} />
          {on === undefined ? "Not read" : on ? "On" : "Off"}
        </span>
        {on && by !== undefined && by !== SET_BY.NONE ? <p className="tnum mt-0.5 text-[0.68rem] text-faint">set by {SET_BY_TEXT[by] ?? by}</p> : null}
      </div>
    </li>
  );
}

export function SafetyScreen() {
  const sf = useSafety();
  const st = useStrategy();
  const { dispatch } = useFixture();
  const sell = useFeeQuote(true, -1n);
  const o = sf.oracle;
  const age = o.ageSeconds;
  const alertAge = sf.hook ? Number(sf.hook.oracleAlertAge) : ORACLE_ALERT_AGE_S;
  const maxAge = sf.hook ? Number(sf.hook.maxOracleAge) : MAX_ORACLE_AGE_S;
  const devAlert = sf.hook ? Number(sf.hook.maxPoolOracleDeviationBps) : POOL_ORACLE_ALERT_BPS;
  const navBps = sf.navGuardBps !== undefined ? Number(sf.navGuardBps) : Number(NAV_GUARD_DEVIATION_BPS);
  const dev = o.oraclePrice && o.poolPrice ? deviationBps(o.poolPrice, o.oraclePrice) : undefined;
  const absDev = dev !== undefined ? Math.abs(dev) : undefined;

  const stale = age !== undefined && age > maxAge;
  const aging = age !== undefined && age > alertAge;
  const held = o.heldSince !== undefined && o.heldSince > 0n;
  const devGuard = absDev !== undefined && absDev > navBps;
  const navPaused = st.status === "guard";
  const surchargeOff = sf.surchargePaused === true;
  const lm = o.oracle?.lastMove;

  let headline: { title: string; text: string; tone: string; Icon: typeof CheckCircle2 } = {
    title: "All clear",
    text: "The oracle is fresh, nothing is held, and the pool tracks the oracle. Swaps, NAV, deposits and withdrawals all run normally.",
    tone: "text-active",
    Icon: CheckCircle2,
  };
  if (navPaused || stale || held || devGuard) {
    const why = [
      stale && `the oracle is ${age} s old (limit ${maxAge} s)`,
      held && "an oracle update is held by the change bound",
      devGuard && `the pool is ${absDev?.toFixed(0)} bps from the oracle (guard ${navBps} bps)`,
      sf.guardReasons?.includes("manual") && "the demo switch tripped the guard",
    ].filter(Boolean);
    headline = {
      title: "NAV paused",
      text: `${why.length ? `Because ${why.join(", and ")}, ` : ""}NAV can't be priced: deposits and withdrawals are paused. ${stale ? "Swaps continue at the base fee." : "Swaps continue."}`,
      tone: "text-lapsed",
      Icon: PauseCircle,
    };
  } else if (aging || (absDev !== undefined && absDev > devAlert) || surchargeOff) {
    headline = {
      title: "Watch",
      text: [
        aging && `The oracle is ${age} s old: past the ${alertAge} s alert, still under the ${maxAge} s limit.`,
        absDev !== undefined && absDev > devAlert && `The pool is ${absDev.toFixed(1)} bps from the oracle: swaps raise an alert (above ${devAlert} bps).`,
        surchargeOff && "The guardian has switched the surcharge off: every swap pays the base fee.",
      ]
        .filter(Boolean)
        .join(" "),
      tone: "text-partial",
      Icon: ShieldAlert,
    };
  }

  const probe = () => {
    const q = sell.quote;
    if (!q || !o.oraclePrice) return;
    const amountIn = parseEther("0.01");
    const priceMicro = BigInt(Math.round(o.oraclePrice * 1e6));
    const feeEth = (amountIn * BigInt(q.feePips)) / 1_000_000n;
    dispatch({
      type: "swap",
      record: {
        zeroForOne: true,
        amount0: -amountIn,
        amount1: ((amountIn - feeEth) * priceMicro) / 10n ** 18n,
        feePips: q.feePips,
        multiplierWad: q.multiplierWad,
        flagged: q.multiplierWad > WAD,
        oracleAge: BigInt(age ?? 0),
        reason: q.reason,
      },
      feeUsdc: (feeEth * priceMicro) / 10n ** 18n,
    });
  };

  const rules = [
    { when: `Oracle older than ${alertAge} s`, swaps: "Normal fee; the swap raises an alert", nav: "Runs", active: aging && !stale },
    { when: `Oracle older than ${maxAge} s`, swaps: "Continue at the base fee (fail-open)", nav: "Paused", active: stale },
    { when: "Oracle update held (heldSince ≠ 0)", swaps: "Continue, priced from the stored state", nav: "Paused", active: held },
    { when: `Pool more than ${devAlert} bps from the oracle`, swaps: "Continue; the swap raises an alert", nav: "Runs", active: absDev !== undefined && absDev > devAlert && !devGuard },
    { when: `Pool more than ${navBps} bps from the oracle`, swaps: "Continue", nav: "Paused", active: devGuard },
    { when: "Guardian: surcharge off", swaps: "Continue at the base fee", nav: "Runs", active: surchargeOff },
  ];

  return (
    <div className="space-y-6">
      <PageHeader
        title="Oracle and safety"
        description="The checks between the signed price and your money. Swaps never stop: the hook fails open to the base fee. NAV-priced actions (deposits, withdrawals) pause whenever the price can't be trusted."
        actions={<SourceNote />}
      />

      <section className={cn("rise flex items-start gap-4 rounded-2xl p-5 sm:p-6", headline.tone === "text-active" ? "on-light" : "surface")} aria-live="polite">
        <headline.Icon className={cn("mt-0.5 size-6 shrink-0", headline.tone)} />
        <div>
          <h2 className={cn("text-sm font-semibold tracking-[-0.01em]", headline.tone)}>{headline.title}</h2>
          <p className="mt-1 max-w-3xl text-sm leading-relaxed text-muted">{headline.text}</p>
        </div>
      </section>

      <div className="grid gap-6 lg:grid-cols-2">
        <Panel
          title="Oracle"
          aside={
            <span className={cn("tnum inline-flex items-center gap-1.5 text-xs font-medium", stale ? "text-lapsed" : aging ? "text-partial" : "text-active")}>
              <span className={cn("size-2 rounded-full", stale ? "bg-lapsed" : aging ? "bg-partial" : "bg-active live-dot")} />
              {stale ? "Stale" : aging ? "Old" : "Fresh"}
            </span>
          }
        >
          <div className="flex items-end justify-between gap-4">
            <div>
              <p className="eyebrow">Price · USDC per ETH</p>
              <p className="readout mt-1.5 text-[2.25rem]">{o.oraclePrice !== undefined ? formatPrice(o.oraclePrice) : "…"}</p>
            </div>
            <div className="text-right">
              <p className="eyebrow">Age</p>
              <p className={cn("readout mt-1.5 text-[1.375rem]", stale ? "text-lapsed" : aging && "text-partial")}>{age !== undefined ? formatAge(age) : "…"}</p>
            </div>
          </div>
          <div className="mt-4">
            <ThresholdMeter
              label="Oracle age in seconds"
              value={age ?? 0}
              alert={alertAge}
              limit={maxAge}
              max={maxAge * 1.15}
              unit="s"
              alertLabel="alert"
              limitLabel="stale"
            />
          </div>
          <dl className="mt-5 divide-y divide-line border-t border-line">
            <Row
              label="Signers"
              value={`${sf.quorum !== undefined ? sf.quorum.toString() : "…"} of ${sf.signers !== undefined ? sf.signers.toString() : "?"} must sign${sf.lastSignerCount !== undefined ? ` · last update ${sf.lastSignerCount.toString()}` : ""}`}
            />
            <Row
              label="Held update (heldSince)"
              value={
                o.heldSince === undefined ? (
                  <span className="text-faint">Not available</span>
                ) : held ? (
                  <span className="text-partial">Held for {formatAge(o.nowSeconds - Number(o.heldSince))}</span>
                ) : (
                  "Nothing held"
                )
              }
            />
            <Row label="Last move" value={lm && lm.direction !== 0n ? `${lm.direction > 0n ? "+" : "−"}${lm.sizeBps.toString()} bps · ${formatAge(o.nowSeconds - Number(lm.timestamp))} ago` : "None recorded"} />
            <Row
              label="Change bound"
              value={`${sf.maxChangeBps !== undefined ? sf.maxChangeBps.toString() : "…"} bps + ${sf.recoveryRateBps !== undefined ? sf.recoveryRateBps.toString() : "…"} bps/s since the last update`}
            />
          </dl>
          <p className="mt-3 text-xs leading-relaxed text-faint">
            A larger jump is held, not dropped: heldSince is set, NAV pauses, and the update goes through once the bound has grown
            enough, or a closer price arrives.
          </p>
        </Panel>

        <Panel
          title="Pool vs oracle"
          aside={
            absDev !== undefined ? (
              <span className={cn("tnum inline-flex items-center gap-1.5 text-xs font-medium", devGuard ? "text-lapsed" : absDev > devAlert ? "text-partial" : "text-active")}>
                <span className={cn("size-2 rounded-full", devGuard ? "bg-lapsed" : absDev > devAlert ? "bg-partial" : "bg-active")} />
                {devGuard ? "NAV guard" : absDev > devAlert ? "Alert" : "Tracking"}
              </span>
            ) : null
          }
        >
          <div className="flex items-end gap-4">
            <p className={cn("readout text-[2.25rem]", devGuard ? "text-lapsed" : absDev !== undefined && absDev > devAlert && "text-partial")}>
              {dev !== undefined ? `${dev >= 0 ? "+" : "−"}${Math.abs(dev).toFixed(1)}` : "…"}
            </p>
            <p className="tnum pb-1.5 text-sm text-muted">bps from the oracle</p>
          </div>
          <div className="mt-4">
            <ThresholdMeter
              label="Pool vs oracle deviation in bps"
              value={absDev ?? 0}
              alert={devAlert}
              limit={navBps}
              max={navBps * 1.3}
              unit="bps"
              alertLabel="alert"
              limitLabel="NAV guard"
            />
          </div>
          <dl className="mt-5 divide-y divide-line border-t border-line">
            <Row label="Pool price" value={o.poolPrice !== undefined ? formatPrice(o.poolPrice) : "…"} />
            <Row label="Oracle price" value={o.oraclePrice !== undefined ? formatPrice(o.oraclePrice) : "…"} />
            <Row label="Alert (hook)" value={`above ${devAlert} bps`} />
            <Row label="NAV guard (strategy)" value={`above ${navBps} bps`} />
          </dl>

          <div className="mt-5 border-t border-line pt-4">
            <p className="eyebrow">Switches</p>
            <ul className="mt-1 divide-y divide-line">
              <Flag
                label="Surcharge paused (hook)"
                on={sf.surchargePaused}
                by={sf.setBy?.[2]}
                detail="hook.surchargePaused(): every swap pays the base fee"
              />
              <Flag
                label={`Surcharge mode · ${sf.guardian ? (MODE_TEXT[sf.guardian.surchargeMode] ?? sf.guardian.surchargeMode) : "…"}`}
                on={sf.guardian ? sf.guardian.surchargeMode !== SURCHARGE_MODE.NORMAL : undefined}
                by={sf.guardian?.surchargeMode === SURCHARGE_MODE.OFF ? sf.setBy?.[2] : sf.setBy?.[1]}
                detail="Guardian: reduced when the kept share is < 75%, off when < 50%"
              />
              <Flag label="Fallback range" on={sf.guardian?.fallbackActive} by={sf.setBy?.[3]} detail="Guardian: wider, passive range" />
              <Flag label="Deposits paused" on={sf.guardian?.depositsPaused} by={sf.setBy?.[4]} detail="Guardian: withdrawals stay open" />
              <Flag label="Exit mode" on={sf.guardian?.exitMode} by={sf.setBy?.[5]} detail="Guardian multisig only: liquidity pulled, deposits paused" />
            </ul>
          </div>
        </Panel>
      </div>

      <Panel title="What pauses, and when">
        <div className="overflow-x-auto">
          <table className="w-full min-w-[36rem] text-left text-[0.8125rem]">
            <thead>
              <tr className="tnum border-b border-line text-[0.68rem] text-faint">
                <th className="py-2 pr-4 font-normal">When</th>
                <th className="py-2 pr-4 font-normal">Swaps</th>
                <th className="py-2 pr-4 font-normal">NAV, deposits and withdrawals</th>
              </tr>
            </thead>
            <tbody>
              {rules.map((r) => (
                <tr key={r.when} className={cn("border-b border-line last:border-none", r.active && "bg-partial/10")}>
                  <td className="py-2.5 pr-4">
                    <span className={cn("inline-flex items-center gap-2", r.active ? "font-medium text-text" : "text-muted")}>
                      <span className={cn("size-1.5 rounded-full", r.active ? "bg-partial" : "bg-line-strong")} />
                      {r.when}
                      {r.active ? <span className="rounded-md bg-partial/15 px-1.5 py-0.5 text-[0.62rem] text-partial">now</span> : null}
                    </span>
                  </td>
                  <td className="py-2.5 pr-4 text-muted">{r.swaps}</td>
                  <td className={cn("py-2.5 pr-4", r.nav === "Paused" ? "text-lapsed" : "text-active")}>{r.nav}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="mt-3 text-xs leading-relaxed text-faint">
          While NAV is paused, the vault can&apos;t price shares, so deposits and withdrawals revert until a fresh, accepted oracle update
          brings the pool and the oracle back together. Swaps keep working throughout; nobody can stop them.
        </p>
      </Panel>

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.6fr)_minmax(0,1fr)]">
        <div className="space-y-6">
          <ActivityList
            title="Alerts"
            entries={sf.alerts}
            status={sf.logsStatus}
            empty={IS_FIXTURE ? "No alerts: every swap so far saw a fresh oracle and a pool on the oracle. Try the switches, then a test swap." : "No alerts in the last few hours."}
          />
          <ActivityList title="Oracle updates and switches" entries={sf.oracleEvents} status={sf.logsStatus} empty="No oracle updates in the last few hours." />
        </div>
        {IS_FIXTURE ? (
          <div className="space-y-6 self-start">
            <Panel title="Test swap">
              <p className="text-sm leading-relaxed text-muted">
                Sell 0.01 ETH now and see what the hook does with the current switches: the fee it charges and the alerts it emits.
              </p>
              <Button className="mt-3" size="sm" variant="primary" onClick={probe} disabled={!sell.quote}>
                Sell 0.01 ETH
              </Button>
            </Panel>
            <DemoControls className="self-start" />
          </div>
        ) : null}
      </div>
    </div>
  );
}
