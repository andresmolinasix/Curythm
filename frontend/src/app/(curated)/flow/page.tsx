"use client";

import { ArrowDown, ArrowUp } from "lucide-react";
import { FeeClasses } from "@/components/flow/fee-classes";
import { FlowFeed } from "@/components/flow/flow-feed";
import { SurchargeWindow } from "@/components/flow/surcharge-window";
import { Button, PageHeader, Panel } from "@/components/ui";
import { useToxicFlow } from "@/lib/curated/useToxicFlow";

/** Screen 4 · Fees and toxic flow (demo steps 3 to 5). */
export default function FlowPage() {
  const { state, params, pushMove, source } = useToxicFlow();

  return (
    <>
      <PageHeader
        title="Fees and toxic flow"
        description="After a sharp oracle move, swaps that chase it pay a surcharge for a few seconds. This is where the pool tells toxic flow from ordinary trades, and what each class paid."
        actions={
          source === "fixture" ? (
            <>
              <span
                className="inline-flex h-9 items-center gap-1.5 rounded-full border border-pulse/40 bg-pulse/10 px-3.5 text-xs font-medium text-pulse"
                title="Simulated until the contracts are deployed"
              >
                <span className="live-dot size-1.5 rounded-full bg-pulse" /> Demo data
              </span>
              <Button variant="primary" onClick={() => pushMove(7)}>
                <ArrowUp className="size-4" /> +7 bps move
              </Button>
              <Button onClick={() => pushMove(-7)}>
                <ArrowDown className="size-4" /> −7 bps move
              </Button>
            </>
          ) : null
        }
      />

      {state === null ? (
        <Panel>
          <p className="text-sm text-muted">Loading…</p>
        </Panel>
      ) : (
        <div className="grid items-start gap-4 xl:grid-cols-[minmax(0,1fr)_minmax(0,1fr)]">
          <div className="flex min-w-0 flex-col gap-4">
            <SurchargeWindow className="rise" state={state} params={params} />
            <FeeClasses className="rise [animation-delay:80ms]" risk={state.risk} params={params} />
          </div>
          <FlowFeed className="rise min-w-0 [animation-delay:160ms]" feed={state.feed} />
        </div>
      )}
    </>
  );
}
