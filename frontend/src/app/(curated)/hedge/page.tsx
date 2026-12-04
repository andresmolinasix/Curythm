"use client";

import { TrendingDown, TrendingUp } from "lucide-react";
import { GapGauge } from "@/components/hedge/gap-gauge";
import { HedgeFeed } from "@/components/hedge/hedge-feed";
import { NavPanel } from "@/components/hedge/nav-panel";
import { PerpPanel } from "@/components/hedge/perp-panel";
import { Button, PageHeader, Panel } from "@/components/ui";
import { hedgeBand, nav } from "@/lib/curated/hedge-fixture";
import { useHedge } from "@/lib/curated/useHedge";

/** Screen 5 · Hedge (demo steps 5, 6 and 8). */
export default function HedgePage() {
  const { state, params, movePrice, source } = useHedge();

  return (
    <>
      <PageHeader
        title="Hedge"
        description="The vault's liquidity leaves it long ETH; a short perp offsets that. When the uncovered part drifts past the band, the keeper rebalances and reports on-chain. Hedge equity is part of NAV."
        actions={
          source === "fixture" ? (
            <>
              <span
                className="inline-flex h-9 items-center gap-1.5 rounded-full border border-pulse/40 bg-pulse/10 px-3.5 text-xs font-medium text-pulse"
                title="Simulated until the contracts are deployed"
              >
                <span className="live-dot size-1.5 rounded-full bg-pulse" /> Demo data
              </span>
              <Button variant="primary" onClick={() => movePrice(150)}>
                <TrendingUp className="size-4" /> ETH +1.5%
              </Button>
              <Button onClick={() => movePrice(-150)}>
                <TrendingDown className="size-4" /> ETH −1.5%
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
            <GapGauge className="rise" state={state} band={hedgeBand(state, params)} />
            <NavPanel className="rise [animation-delay:80ms]" nav={nav(state)} deposits={state.deposits} />
          </div>
          <div className="flex min-w-0 flex-col gap-4">
            <PerpPanel className="rise [animation-delay:60ms]" report={state.latest} params={params} />
            <HedgeFeed className="rise [animation-delay:140ms]" feed={state.feed} />
          </div>
        </div>
      )}
    </>
  );
}
