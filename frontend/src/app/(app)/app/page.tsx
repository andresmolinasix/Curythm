"use client";

import Link from "next/link";
import { ArrowRight, Plus } from "lucide-react";
import { useAccount } from "wagmi";
import { ActivityFeed } from "@/components/activity-feed";
import { Instrument } from "@/components/instrument";
import { PositionCard } from "@/components/position-card";
import { ReserveOverview } from "@/components/reserve-overview";
import { Button, PageHeader, Panel } from "@/components/ui";
import { formatUsd } from "@/lib/protocol/depth";
import { formatPrice } from "@/lib/protocol/poolMath";
import { useMarketDepth, useOptionResizes } from "@/lib/protocol/useLiveOption";
import { usePositions } from "@/lib/protocol/usePositions";
import { cn } from "@/lib/utils";

export default function OverviewPage() {
  return (
    <>
      <PageHeader
        title="Overview"
        description="The ETH / USDC pool, the reserve that backs coverage, and your positions, read live from the chain."
        actions={
          <Link href="/open">
            <Button variant="primary">
              <Plus className="size-4" /> Open a position
            </Button>
          </Link>
        }
      />

      {/* Main column + fixed side column; each stacks at its content's height so edges stay aligned. */}
      <div className="grid items-start gap-4 lg:grid-cols-[minmax(0,1fr)_22.5rem]">
        <div className="flex min-w-0 flex-col gap-4">
          <Instrument className="rise" />
          <ReserveOverview className="rise [animation-delay:120ms]" />
          <ActivityFeed />
        </div>
        <aside className="flex min-w-0 flex-col gap-4">
          <OptionModule className="rise [animation-delay:60ms]" />
          <PositionsModule className="rise [animation-delay:180ms]" />
        </aside>
      </div>
    </>
  );
}

function OptionModule({ className }: { className?: string }) {
  const depth = useMarketDepth();
  const { resizes, status } = useOptionResizes(depth.data?.bands);
  const recent = resizes.slice(0, 4);

  return (
    <Panel
      className={className}
      title="Live option"
      aside={
        <span className="inline-flex items-center gap-1.5 text-xs text-muted">
          <span className={cn("size-1.5 rounded-full", status === "live" ? "live-dot bg-active" : "bg-faint")} />
          Resizes every trade
        </span>
      }
    >
      <p className="eyebrow">Size now</p>
      <p className="readout mt-2 text-[2rem] text-lavender">{depth.data ? formatUsd(depth.data.optionValue) : "…"}</p>
      <p className="mt-2 text-[0.75rem] text-muted">Sized by the liquidity working at the current price.</p>

      <p className="eyebrow mt-5 pb-2">Recent resizes</p>
      <ol className="divide-y divide-line border-y border-line">
        {recent.length === 0 ? (
          <li className="py-3 text-xs text-faint">{status === "loading" ? "Loading trades…" : "No trades in the last few hours."}</li>
        ) : (
          recent.map((r) => (
            <li key={r.key} className="tnum flex items-baseline justify-between gap-3 py-2.5 text-[0.72rem]">
              <span className="text-faint">#{r.block.toString()}</span>
              <span className="text-muted">@ {formatPrice(r.price)}</span>
              <span className={cn(r.delta === undefined ? "text-text" : r.delta >= 0 ? "text-active" : "text-lapsed")}>
                {formatUsd(r.value)}
              </span>
            </li>
          ))
        )}
      </ol>

      <Link href="/option" className="group mt-4 inline-flex items-center gap-1.5 text-[0.8125rem] font-medium text-accent-ink">
        Open the live option <ArrowRight className="size-4 transition-transform group-hover:translate-x-0.5" />
      </Link>
    </Panel>
  );
}

function PositionsModule({ className }: { className?: string }) {
  const { isConnected } = useAccount();
  const { positions } = usePositions();

  return (
    <Panel
      className={className}
      title={isConnected ? "Your positions" : "Positions"}
      aside={
        positions.length ? (
          <Link href="/positions" className="text-xs text-muted hover:text-text">
            Manage {positions.length} →
          </Link>
        ) : null
      }
      flush
    >
      {positions.length ? (
        <>
          <div className="divide-y divide-line border-b border-line">
            {positions.slice(0, 5).map((p) => (
              <PositionCard key={p.tokenId.toString()} position={p} compact />
            ))}
          </div>
          <div className="flex items-center justify-between gap-3 px-5 py-3">
            <p className="text-[0.75rem] text-faint">Updates every few seconds</p>
            <Link href="/open">
              <Button size="sm">
                <Plus className="size-3.5" /> New position
              </Button>
            </Link>
          </div>
        </>
      ) : (
        <div className="flex flex-col items-start gap-4 p-4 sm:p-5">
          <p className="text-sm text-muted">
            {isConnected
              ? "No positions yet. Open one with coverage and it shows up here with its loss and what the reserve owes you."
              : "Connect your wallet to see your positions, or open your first one."}
          </p>
          <Link href="/open">
            <Button size="sm">
              <Plus className="size-3.5" /> Open a position
            </Button>
          </Link>
        </div>
      )}
    </Panel>
  );
}
