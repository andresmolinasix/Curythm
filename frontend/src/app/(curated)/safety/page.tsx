"use client";

import { FastForward, Power, TrendingDown, Waves } from "lucide-react";
import { GuardianPanel } from "@/components/safety/guardian-panel";
import { NavGuard } from "@/components/safety/nav-guard";
import { OraclePanel } from "@/components/safety/oracle-panel";
import { SafetyFeed } from "@/components/safety/safety-feed";
import { Button, PageHeader, Panel } from "@/components/ui";
import { useSafety } from "@/lib/curated/useSafety";

/** Screen 6 · Oracle and safety (demo step 3 and the guards). */
export default function SafetyPage() {
  const { state, params, dispatch, advance, source } = useSafety();

  return (
    <>
      <PageHeader
        title="Oracle and safety"
        description="Where the price comes from, and why the vault sometimes stops taking deposits and withdrawals: a stale price, a held update or a pool pushed away from the oracle. Swaps never stop."
        actions={
          source === "fixture" ? (
            <span
              className="inline-flex h-9 items-center gap-1.5 rounded-full border border-pulse/40 bg-pulse/10 px-3.5 text-xs font-medium text-pulse"
              title="Simulated until the contracts are deployed"
            >
              <span className="live-dot size-1.5 rounded-full bg-pulse" /> Demo data
            </span>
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
            <NavGuard className="rise" state={state} params={params} />
            {source === "fixture" ? (
              <Panel className="rise [animation-delay:80ms]" title="Demo controls" aside={<span className="text-xs text-faint">fixture only</span>}>
                <div className="flex flex-wrap gap-2">
                  <Button variant="primary" onClick={() => dispatch({ type: "crash", bps: -800 })}>
                    <TrendingDown className="size-4" /> ETH crashes 8%
                  </Button>
                  <Button onClick={() => dispatch({ type: "updaters", online: !state.updatersOnline })}>
                    <Power className="size-4" /> {state.updatersOnline ? "Stop updaters" : "Restart updaters"}
                  </Button>
                  <Button onClick={() => dispatch({ type: "poolShock", bps: 90 })}>
                    <Waves className="size-4" /> Push the pool 0.9%
                  </Button>
                  <Button onClick={() => advance(60)}>
                    <FastForward className="size-4" /> Skip 1 min
                  </Button>
                  <Button variant="ghost" onClick={() => dispatch({ type: "pauseDeposits", paused: !state.guardian.depositsPaused })}>
                    {state.guardian.depositsPaused ? "Monitor unpauses deposits" : "Monitor pauses deposits"}
                  </Button>
                </div>
                <p className="mt-3 text-[0.75rem] leading-relaxed text-muted">
                  A crash larger than the bound is held, not rejected: the bound grows {params.recoveryRateBps} bps a second until it admits the
                  price (~2 min for 8%). Stopping the updaters lets the price age past {params.oracleAlertAge} s (alert) and {params.maxOracleAge} s
                  (stale); skip ahead to see it.
                </p>
              </Panel>
            ) : null}
          </div>
          <div className="flex min-w-0 flex-col gap-4">
            <OraclePanel className="rise [animation-delay:60ms]" state={state} params={params} />
            <GuardianPanel className="rise [animation-delay:120ms]" state={state} />
            <SafetyFeed className="rise [animation-delay:180ms]" feed={state.feed} />
          </div>
        </div>
      )}
    </>
  );
}
