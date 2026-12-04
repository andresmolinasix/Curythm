"use client";

import { Panel } from "@/components/ui";
import { clock, eth, usd } from "@/lib/curated/format";
import type { HedgeEvent } from "@/lib/curated/hedge-fixture";
import { cn } from "@/lib/utils";

/** HedgeIntentRaised (hook), HedgeReported (reporter) and HedgePositionSet (RiskEngine). Newest first. */
export function HedgeFeed({ feed, className }: { feed: HedgeEvent[]; className?: string }) {
  return (
    <Panel
      className={className}
      title="Hedge events"
      flush
      aside={
        <span className="inline-flex items-center gap-1.5 text-xs text-muted">
          <span className="live-dot size-1.5 rounded-full bg-active" /> Live
        </span>
      }
    >
      {feed.length === 0 ? (
        <p className="p-5 text-sm text-muted">No hedge events yet.</p>
      ) : (
        <ol className="max-h-[30rem] overflow-y-auto">
          {feed.map((e) => (
            <li
              key={e.id}
              className={cn(
                "flex items-center gap-3 border-b border-line px-5 py-2.5 text-[0.78rem] last:border-none",
                e.kind === "intent" && "bg-partial/[0.06]",
                e.kind === "reported" && e.rebalance && "bg-accent/[0.08]",
              )}
            >
              <span className="tnum w-14 shrink-0 text-[0.7rem] text-faint">{clock(e.t)}</span>
              <Row e={e} />
            </li>
          ))}
        </ol>
      )}
    </Panel>
  );
}

function Tag({ children, tone }: { children: React.ReactNode; tone: string }) {
  return <span className={cn("w-32 shrink-0 truncate rounded-full px-2 py-0.5 text-center text-[0.6875rem] font-medium", tone)}>{children}</span>;
}

function Row({ e }: { e: HedgeEvent }) {
  switch (e.kind) {
    case "intent":
      return (
        <>
          <Tag tone="bg-partial/15 text-partial">HedgeIntentRaised</Tag>
          <span className="tnum flex-1 text-text">
            gap {eth(e.gap, 3, true)} &gt; band {eth(e.band, 3)}
            <span className="text-faint"> · {e.swaps} swap{e.swaps === 1 ? "" : "s"}</span>
          </span>
        </>
      );
    case "reported":
      return (
        <>
          <Tag tone={e.rebalance ? "bg-accent/15 text-accent-ink" : "bg-raised text-muted"}>HedgeReported</Tag>
          <span className={cn("tnum flex-1", e.rebalance ? "text-text" : "text-muted")}>
            {e.rebalance ? "Rebalanced to " : "Equity refresh · "}
            {eth(e.position, 2, true)} · equity {usd(e.equityUsdc, 2)}
            <span className="text-faint"> · #{e.nonce}</span>
          </span>
        </>
      );
    case "positionSet":
      return (
        <>
          <Tag tone="border border-pulse/40 bg-pulse/10 text-pulse">HedgePositionSet</Tag>
          <span className="tnum flex-1 text-text">RiskEngine hedge {eth(e.hedgePosition, 2, true)}</span>
        </>
      );
  }
}
