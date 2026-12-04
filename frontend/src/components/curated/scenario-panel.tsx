"use client";

import { Play, Square } from "lucide-react";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Button, Panel } from "@/components/ui";
import { cn } from "@/lib/utils";

/**
 * DEMO ONLY: drives the volatility scenario (`script/demo/scenario.py`) from the browser through `/api/scenario`
 * and narrates it: phase tracker, what to watch, running counters and the event feed. Renders nothing unless the
 * server says the runner is available (operator on, demo chain, SCENARIO_DEMO_DIR set).
 */

type Snapshot = {
  ok: boolean;
  enabled?: boolean;
  reason?: string;
  error?: string;
  runId: number;
  running: boolean;
  phases: string[];
  exitCode: number | null;
  stopped: boolean;
  total: number;
  from: number;
  lines: string[];
  keepAlive: boolean;
  keepAliveLast: { at: number; ok: boolean; note: string } | null;
};

const PHASES = [
  { id: "setup", n: 0, label: "Setup", watch: "Vault: the deposit; Strategy: the range appears." },
  { id: "calm", n: 1, label: "Calm", watch: "Top bar: “Fee now” stays at 0.30%; the feed shows ordinary swaps." },
  {
    id: "shock",
    n: 2,
    label: "Shock",
    watch: "Top bar: the oracle jumps and “Fee now” turns 0.60% on the chasing side; the feed flags the arbitrage as toxic and the hedge keeper answers.",
  },
  { id: "trend", n: 3, label: "Trend", watch: "Active range below: the price leaves the range (OutOfRange), then the keeper re-centres it around the oracle." },
  {
    id: "stall",
    n: 4,
    label: "Stall",
    watch: "The signers stop: the hook alerts at 330 s, the price is stale at 360 s, NAV pauses and a deposit is refused.",
  },
  { id: "recovery", n: 5, label: "Recovery", watch: "A fresh signed price: NAV comes back, a deposit and a redeem go through." },
] as const;

const STORY = ["calm", "shock", "trend", "stall", "recovery"];

const PACES = [
  [0, "Fast"],
  [1, "Normal"],
  [2.5, "Slow"],
] as const;

type Line = { tag: string; text: string; phase?: number };

const TAG_STYLE: Record<string, string> = {
  oracle: "text-lavender border-lavender/30",
  swap: "text-text border-line-strong",
  hook: "text-partial border-partial/40",
  risk: "text-accent-ink border-accent/40",
  hedge: "text-accent-ink border-accent/40",
  keeper: "text-active border-active/40",
  vault: "text-active border-active/40",
  state: "text-muted border-line",
  wait: "text-faint border-line",
  error: "text-lapsed border-lapsed/40",
  info: "text-faint border-line",
};

function parse(raw: string): Line {
  const head = raw.match(/^== (\d)\. (.+) ==$/);
  if (head) return { tag: "phase", text: head[2], phase: Number(head[1]) };
  const m = raw.match(/^\s{3}(\S+)\s+(.*)$/);
  if (!m) return { tag: "info", text: raw.trim() };
  const [, tag, rest] = m;
  if (tag === "x" || tag === "!") return { tag: "error", text: rest };
  if (tag === "...") return { tag: "wait", text: rest };
  if (tag in TAG_STYLE) return { tag, text: rest };
  return { tag: "info", text: raw.trim() };
}

async function call(body?: Record<string, unknown>, from = 0): Promise<Snapshot> {
  const r = await fetch(body ? "/api/scenario" : `/api/scenario?from=${from}`, {
    method: body ? "POST" : "GET",
    headers: body ? { "content-type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
    cache: "no-store",
  });
  return (await r.json()) as Snapshot;
}

export function ScenarioPanel({ className }: { className?: string }) {
  const [snap, setSnap] = useState<Snapshot | null>(null);
  const [lines, setLines] = useState<string[]>([]);
  const [pace, setPace] = useState<number>(1);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const cursor = useRef({ runId: -1, total: 0 });
  const feed = useRef<HTMLOListElement>(null);
  const snapRef = useRef<Snapshot | null>(null);

  const absorb = useCallback((s: Snapshot) => {
    if (!s.ok && s.error) {
      setError(s.error);
      return;
    }
    setSnap(s);
    snapRef.current = s;
    if (s.runId !== cursor.current.runId) {
      cursor.current = { runId: s.runId, total: 0 };
      if (s.from === 0) setLines(s.lines);
      else setLines([]);
    } else if (s.lines.length > 0) {
      setLines((prev) => [...prev, ...s.lines]);
    }
    cursor.current.total = s.from + s.lines.length;
  }, []);

  const poll = useCallback(async () => {
    try {
      absorb(await call(undefined, cursor.current.total));
    } catch {
      /* the dev server restarting; try again on the next tick */
    }
  }, [absorb]);

  useEffect(() => {
    let alive = true;
    let timer: ReturnType<typeof setTimeout>;
    const loop = async () => {
      await poll();
      if (alive) timer = setTimeout(loop, snapRef.current?.running ? 700 : 4000);
    };
    void loop();
    return () => {
      alive = false;
      clearTimeout(timer);
    };
  }, [poll]);

  useEffect(() => {
    const el = feed.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [lines.length]);

  const act = async (body: Record<string, unknown>) => {
    setBusy(true);
    setError(null);
    try {
      const s = await call(body);
      if (!s.ok) setError(s.error ?? "The request failed.");
      else absorb(s);
      if (body.action === "start") setTimeout(() => void poll(), 300);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const parsed = useMemo(() => lines.map(parse), [lines]);

  const view = useMemo(() => {
    let current: number | undefined;
    const seen = new Set<number>();
    let flagged = 0;
    let ordinary = 0;
    let hedges = 0;
    let alerts = 0;
    let recentres = 0;
    let lastState: string | undefined;
    for (const l of parsed) {
      if (l.tag === "phase" && l.phase !== undefined) {
        if (current !== undefined) seen.add(current);
        current = l.phase;
      } else if (l.tag === "swap") {
        if (l.text.includes("FLAGGED")) flagged += 1;
        else ordinary += 1;
      } else if (l.tag === "hedge") hedges += 1;
      else if (l.tag === "hook" && l.text.startsWith("ALERT")) alerts += 1;
      else if (l.tag === "keeper" && l.text.startsWith("re-centred")) recentres += 1;
      else if (l.tag === "state") lastState = l.text;
    }
    return { current, seen, flagged, ordinary, hedges, alerts, recentres, lastState };
  }, [parsed]);

  if (!snap || snap.enabled === false) return null;

  const running = snap.running;
  const done = !running && snap.runId > 0;
  const failed = done && !snap.stopped && snap.exitCode !== 0;
  const shown = PHASES.filter((p) => p.id !== "setup" || snap.phases.includes("setup"));
  const active = PHASES.find((p) => p.n === view.current);
  const nav = view.lastState?.match(/NAV (.+?) USDC/)?.[1];

  const statusPill = running
    ? { text: `Running · ${active?.label ?? "starting"}`, tone: "text-accent-ink", dot: "bg-accent animate-pulse" }
    : snap.runId === 0
      ? { text: "Ready", tone: "text-muted", dot: "bg-faint" }
      : snap.stopped
        ? { text: "Stopped", tone: "text-partial", dot: "bg-partial" }
        : failed
          ? { text: `Failed · exit ${snap.exitCode}`, tone: "text-lapsed", dot: "bg-lapsed" }
          : { text: "Complete", tone: "text-active", dot: "bg-active" };

  return (
    <Panel
      className={cn("border border-accent/30", className)}
      title={
        <span className="inline-flex items-center gap-2">
          Volatility scenario
          <span className="rounded-md border border-line-strong px-1.5 py-0.5 text-[0.68rem] font-normal text-faint">demo</span>
        </span>
      }
      aside={
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", statusPill.tone)}>
          <span className={cn("size-2 rounded-full", statusPill.dot)} />
          {statusPill.text}
        </span>
      }
    >
      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.25fr)]">
        {/* Controls and narration */}
        <div className="space-y-5">
          <div className="flex flex-wrap items-center gap-2">
            <Button variant="primary" disabled={running || busy} onClick={() => void act({ action: "start", phases: STORY, pace })}>
              <Play className="size-3.5" /> Run the full story
            </Button>
            <Button variant="warning" disabled={!running || busy} onClick={() => void act({ action: "stop" })}>
              <Square className="size-3.5" /> Stop
            </Button>
            <div role="radiogroup" aria-label="Pace" className="ml-auto flex gap-1 rounded-full border border-line p-1">
              {PACES.map(([v, label]) => (
                <button
                  key={label}
                  type="button"
                  role="radio"
                  aria-checked={pace === v}
                  onClick={() => setPace(v)}
                  className={cn(
                    "h-7 rounded-full px-3 text-[0.7rem] font-medium transition-colors",
                    pace === v ? "bg-lavender text-graphite" : "text-muted hover:text-text",
                  )}
                >
                  {label}
                </button>
              ))}
            </div>
          </div>

          {/* Phase tracker: click a phase to run it on its own */}
          <ol className="grid gap-1.5" style={{ gridTemplateColumns: `repeat(${shown.length}, minmax(0, 1fr))` }}>
            {shown.map((p) => {
              const isActive = running && view.current === p.n;
              const isDone = view.seen.has(p.n) || (done && !snap.stopped && !failed && snap.phases.includes(p.id) && view.current !== undefined && p.n <= view.current);
              return (
                <li key={p.id}>
                  <button
                    type="button"
                    disabled={running || busy}
                    onClick={() => void act({ action: "start", phases: [p.id], pace })}
                    title={`Run “${p.label}” on its own`}
                    className={cn(
                      "w-full rounded-xl border px-2 py-2 text-left transition-colors disabled:cursor-default",
                      isActive
                        ? "border-accent bg-accent/15"
                        : isDone
                          ? "border-active/40 bg-active/5"
                          : "border-line hover:border-line-strong hover:bg-raised",
                    )}
                  >
                    <span className="tnum block text-[0.65rem] text-faint">{p.n}</span>
                    <span className={cn("block text-[0.78rem] font-medium", isActive ? "text-text" : isDone ? "text-active" : "text-muted")}>
                      {p.label}
                    </span>
                  </button>
                </li>
              );
            })}
          </ol>

          <div className="rounded-xl bg-raised/60 px-4 py-3">
            <p className="eyebrow mb-1">{active ? `Watch now · ${active.label}` : done ? "Done" : "How it works"}</p>
            <p className="text-sm leading-relaxed text-muted">
              {active
                ? active.watch
                : done
                  ? "The story has ended. Run it again, or click a phase to replay it on its own."
                  : "Run the full story, or click one phase to run just that step. On Anvil the runner skips time forward, so the whole story takes about a minute."}
            </p>
          </div>

          <dl className="grid grid-cols-3 gap-x-4 gap-y-3 border-t border-line pt-4">
            {[
              ["Flagged swaps · 0.60%", view.flagged, "text-accent-ink"],
              ["Ordinary swaps · 0.30%", view.ordinary, "text-text"],
              ["Re-centres", view.recentres, "text-active"],
              ["Hedge reports", view.hedges, "text-accent-ink"],
              ["Hook alerts", view.alerts, "text-partial"],
              ["NAV (USDC)", nav ?? "—", "text-text"],
            ].map(([label, value, tone]) => (
              <div key={label as string}>
                <dt className="text-[0.7rem] text-faint">{label}</dt>
                <dd className={cn("tnum mt-0.5 truncate text-[0.95rem] font-medium", tone as string)} title={String(value)}>
                  {String(value).startsWith("blocked") ? "Paused" : value}
                </dd>
              </div>
            ))}
          </dl>

          <label className="flex cursor-pointer items-start gap-3 border-t border-line pt-4">
            <input
              type="checkbox"
              className="mt-0.5 size-4 accent-[#8840fc]"
              checked={snap.keepAlive}
              disabled={busy}
              onChange={(e) => void act({ action: "keep-alive", on: e.target.checked })}
            />
            <span>
              <span className="block text-[0.8125rem] text-text">Keep the oracle price fresh between runs</span>
              <span className="block text-xs leading-relaxed text-faint">
                Re-signs the pool&apos;s own price every 150 s while no scenario runs, so the vault doesn&apos;t pause while you click
                around.
                {snap.keepAliveLast
                  ? ` Last: ${new Date(snap.keepAliveLast.at).toLocaleTimeString()} · ${snap.keepAliveLast.ok ? snap.keepAliveLast.note : `failed: ${snap.keepAliveLast.note}`}`
                  : ""}
              </span>
            </span>
          </label>

          {error ? <p className="text-xs text-lapsed">{error}</p> : null}
        </div>

        {/* Event feed */}
        <div className="flex min-h-0 flex-col">
          <p className="eyebrow mb-2">Engine events</p>
          <ol
            ref={feed}
            aria-live="polite"
            className="h-[22rem] space-y-1 overflow-y-auto rounded-xl border border-line bg-ink/70 p-3 font-mono text-[0.72rem] leading-relaxed"
          >
            {parsed.length === 0 ? (
              <li className="text-faint">Nothing yet. Press “Run the full story”.</li>
            ) : (
              parsed.map((l, i) =>
                l.tag === "phase" ? (
                  <li key={i} className="pt-2 font-sans text-[0.78rem] font-semibold text-text first:pt-0">
                    {l.phase}. {l.text}
                  </li>
                ) : (
                  <li key={i} className="flex gap-2">
                    <span className={cn("h-fit shrink-0 rounded border px-1 text-[0.62rem] uppercase", TAG_STYLE[l.tag] ?? TAG_STYLE.info)}>
                      {l.tag}
                    </span>
                    <span
                      className={cn(
                        "min-w-0 break-words",
                        l.tag === "error" ? "text-lapsed" : l.text.includes("FLAGGED") ? "text-accent-ink" : "text-muted",
                      )}
                    >
                      {l.text}
                    </span>
                  </li>
                ),
              )
            )}
          </ol>
        </div>
      </div>
    </Panel>
  );
}
