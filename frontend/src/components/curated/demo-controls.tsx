"use client";

import { RotateCcw } from "lucide-react";
import { Button, Panel } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { useFixture } from "@/lib/curated/store";
import { cn } from "@/lib/utils";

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
export function DemoControls({ className, showDeposits = true }: { className?: string; showDeposits?: boolean }) {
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
            hint="The guardian's switch. Redemptions are never paused."
            checked={world.depositsPaused}
            onChange={(paused) => dispatch({ type: "depositsPaused", paused })}
          />
        ) : null}
      </div>
      <p className="mt-3 text-xs leading-relaxed text-faint">
        Numbers come from the lifecycle run (after the re-centre). Writes are simulated in this browser and reset on reload.
      </p>
    </Panel>
  );
}
