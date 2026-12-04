"use client";

import { Panel } from "@/components/ui";
import { clock, usd } from "@/lib/curated/format";
import { ALERT_LABEL, type SafetyEvent } from "@/lib/curated/safety-fixture";
import { cn } from "@/lib/utils";

/** PriceUpdated, UpdateHeld (A4), the hook's Alert and SurchargePausedSet, and Guardian flag changes. */
export function SafetyFeed({ feed, className }: { feed: SafetyEvent[]; className?: string }) {
  return (
    <Panel
      className={className}
      title="Oracle and safety events"
      flush
      aside={
        <span className="inline-flex items-center gap-1.5 text-xs text-muted">
          <span className="live-dot size-1.5 rounded-full bg-active" /> Live
        </span>
      }
    >
      {feed.length === 0 ? (
        <p className="p-5 text-sm text-muted">No events yet.</p>
      ) : (
        <ol className="max-h-[28rem] overflow-y-auto">
          {feed.map((e) => (
            <li
              key={e.id}
              className={cn(
                "flex items-center gap-3 border-b border-line px-5 py-2.5 text-[0.78rem] last:border-none",
                e.kind === "held" && "bg-lapsed/[0.07]",
                e.kind === "alert" && "bg-partial/[0.06]",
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

function Row({ e }: { e: SafetyEvent }) {
  switch (e.kind) {
    case "price":
      return (
        <>
          <Tag tone={e.reason === "retry" ? "bg-accent/15 text-accent-ink" : "bg-raised text-muted"}>PriceUpdated</Tag>
          <span className={cn("tnum flex-1", e.reason === "retry" ? "text-text" : "text-muted")}>
            {usd(e.price, 2)} · {e.reason === "retry" ? "held update accepted" : e.reason}
            <span className="text-faint"> · {e.signerCount} sigs</span>
          </span>
        </>
      );
    case "held":
      return (
        <>
          <Tag tone="bg-lapsed/15 text-lapsed">UpdateHeld</Tag>
          <span className="tnum flex-1 text-text">
            {usd(e.price, 2)} · {Math.round(e.changeBps)} bps &gt; allowed {Math.round(e.allowedBps)}
          </span>
        </>
      );
    case "alert":
      return (
        <>
          <Tag tone="bg-partial/15 text-partial">Alert · {e.code}</Tag>
          <span className="tnum flex-1 text-text">
            {ALERT_LABEL[e.code]} <span className="text-faint">· {e.value}{e.code === 6 ? " bps" : " s"}</span>
          </span>
        </>
      );
    case "surchargePaused":
      return (
        <>
          <Tag tone="border border-pulse/40 bg-pulse/10 text-pulse">SurchargePausedSet</Tag>
          <span className="flex-1 text-text">{e.paused ? "Surcharge paused" : "Surcharge live"}</span>
        </>
      );
    case "guardian":
      return (
        <>
          <Tag tone="border border-pulse/40 bg-pulse/10 text-pulse">Guardian</Tag>
          <span className="flex-1 text-text">{e.text}</span>
        </>
      );
  }
}
