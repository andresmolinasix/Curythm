"use client";

import { RotateCcw } from "lucide-react";
import { Button, Panel } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { MAX_ORACLE_AGE_S, ORACLE_ALERT_AGE_S } from "@/lib/curated/math";
import { fixtureOracleAgeS, useFixture } from "@/lib/curated/store";
import { useNow } from "@/lib/curated/useClock";
import { cn } from "@/lib/utils";

function Segmented<T extends string | number>({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: T;
  options: readonly (readonly [T, string])[];
  onChange: (value: T) => void;
}) {
  return (
    <div>
      <p className="eyebrow mb-1.5">{label}</p>
      <div role="radiogroup" aria-label={label} className="grid gap-1 rounded-full border border-line p-1" style={{ gridTemplateColumns: `repeat(${options.length}, minmax(0, 1fr))` }}>
        {options.map(([v, text]) => (
          <button
            key={String(v)}
            type="button"
            role="radio"
            aria-checked={value === v}
            onClick={() => onChange(v)}
            className={cn(
              "tnum h-8 rounded-full px-2 text-[0.7rem] font-medium transition-colors",
              value === v ? "bg-lavender text-graphite" : "text-muted hover:text-text",
            )}
          >
            {text}
          </button>
        ))}
      </div>
    </div>
  );
}

/** Oracle, pool and guardian switches: every curated screen reads the same world, so all of them react. */
function SafetyControls() {
  const { world, dispatch } = useFixture();
  const now = useNow();
  const age = fixtureOracleAgeS(world, now);
  const ageMode = age > MAX_ORACLE_AGE_S ? "stale" : age > ORACLE_ALERT_AGE_S ? "alert" : "fresh";
  const heldLeft = world.held ? Math.max(0, Math.ceil((world.held.releaseAtMs - now) / 1000)) : 0;
  return (
    <div className="space-y-3 border-t border-line pt-3">
      <Segmented
        label={`Oracle age · now ${age} s`}
        value={ageMode}
        options={[
          ["fresh", "Fresh"],
          ["alert", `${ORACLE_ALERT_AGE_S + 1} s · alert`],
          ["stale", `${MAX_ORACLE_AGE_S + 1} s · stale`],
        ]}
        onChange={(m) =>
          dispatch({
            type: "oracleFrozen",
            atMs: m === "fresh" ? null : Date.now() - ((m === "alert" ? ORACLE_ALERT_AGE_S : MAX_ORACLE_AGE_S) + 1) * 1000,
          })
        }
      />
      <Segmented
        label="Pool vs oracle"
        value={world.poolOffsetBps}
        options={[
          [0, "On the oracle"],
          [15, "+15 bps · alert"],
          [120, "+120 bps · guard"],
        ]}
        onChange={(bps) => dispatch({ type: "poolOffset", bps })}
      />
      <Toggle
        label="Hold an update (+3%)"
        hint={
          world.held
            ? `Held: ${world.held.changeBps} bps > ${world.held.allowedBps} bps allowed. NAV is paused; the bound admits it in ${heldLeft} s.`
            : "The change bound (150 bps + 5 bps/s) holds the update and sets heldSince. Admitted after 30 s."
        }
        checked={Boolean(world.held)}
        onChange={(on) => dispatch(on ? { type: "hold", atMs: Date.now(), changeBps: 300 } : { type: "release", atMs: Date.now() })}
      />
      <Toggle
        label="Guardian: surcharge off"
        hint="hook.setSurchargePaused(true): every swap pays the base fee."
        checked={world.surchargePaused}
        onChange={(paused) => dispatch({ type: "surchargePaused", paused })}
      />
    </div>
  );
}

function Toggle({
  label,
  hint,
  checked,
  onChange,
}: {
  label: string;
  hint: string;
  checked: boolean;
  onChange: (checked: boolean) => void;
}) {
  return (
    <label
      className={cn(
        "flex cursor-pointer items-start gap-3 rounded-xl border p-3 transition-colors has-[:focus-visible]:outline has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-accent",
        checked ? "border-accent/40 bg-accent/[0.06]" : "border-line",
      )}
    >
      <input type="checkbox" checked={checked} onChange={(e) => onChange(e.target.checked)} className="peer sr-only" />
      <span aria-hidden className={cn("relative mt-0.5 h-5 w-9 shrink-0 rounded-full transition-colors", checked ? "bg-accent" : "bg-line-strong")}>
        <span className={cn("absolute top-0.5 size-4 rounded-full bg-white transition-transform", checked ? "translate-x-[1.125rem]" : "translate-x-0.5")} />
      </span>
      <span>
        <span className="block text-sm font-medium">{label}</span>
        <span className="mt-0.5 block text-xs text-muted">{hint}</span>
      </span>
    </label>
  );
}

/** Fixture mode only: switch between the states the screens must handle. */
export function DemoControls({
  className,
  showDeposits = true,
  showSafety = true,
}: {
  className?: string;
  showDeposits?: boolean;
  showSafety?: boolean;
}) {
  const { world, dispatch } = useFixture();
  if (!IS_FIXTURE) return null;

  return (
    <Panel
      className={className}
      title="Demo controls"
      aside={
        <Button size="sm" variant="ghost" onClick={() => dispatch({ type: "scenario", scenario: world.scenario })} title="Back to the state after the re-centre">
          <RotateCcw className="size-3.5" /> Reset
        </Button>
      }
    >
      <div className="space-y-2">
        <div role="radiogroup" aria-label="Wallet" className="grid grid-cols-2 gap-1 rounded-full border border-line p-1">
          {(
            [
              ["depositor", "Depositor of the run"],
              ["fresh", "New wallet"],
            ] as const
          ).map(([value, label]) => (
            <button
              key={value}
              type="button"
              role="radio"
              aria-checked={world.scenario === value}
              onClick={() => dispatch({ type: "scenario", scenario: value })}
              className={cn(
                "h-8 rounded-full text-xs font-medium transition-colors",
                world.scenario === value ? "bg-lavender text-graphite" : "text-muted hover:text-text",
              )}
            >
              {label}
            </button>
          ))}
        </div>
        <Toggle
          label="Trip the price safety guard"
          hint="As if the oracle went stale or the pool moved more than 1% from it."
          checked={world.guardTripped}
          onChange={(tripped) => dispatch({ type: "guard", tripped })}
        />
        {showDeposits ? (
          <Toggle
            label="Pause deposits"
            hint="Guardian.pauseDeposits (set by the multisig). Redemptions are never paused."
            checked={world.depositsPaused}
            onChange={(paused) => dispatch({ type: "depositsPaused", paused })}
          />
        ) : null}
        {showSafety ? <SafetyControls /> : null}
      </div>
      <p className="mt-3 text-xs leading-relaxed text-faint">
        Numbers come from the lifecycle run (after the re-centre). Writes and switches are simulated in this browser, shared by every screen, and reset on reload.
      </p>
    </Panel>
  );
}
