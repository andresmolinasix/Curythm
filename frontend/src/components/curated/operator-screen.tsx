"use client";

import Link from "next/link";
import { AlertTriangle, Check, CircleDashed, Loader2, Play, Square, TriangleAlert, X } from "lucide-react";
import { useState } from "react";
import { SourceNote } from "@/components/curated/parts";
import { Button, PageHeader, Panel } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { MAX_ORACLE_AGE_S, formatAge } from "@/lib/curated/math";
import { useOracle } from "@/lib/curated/useOracle";
import { DEMO_STEPS, useOperator, type OperatorAction, type StepRun } from "@/lib/curated/useOperator";
import { unichainSepolia } from "@/lib/protocol/chain";
import { cn } from "@/lib/utils";

const AGE_WARN_S = 300;

function RunStatus({ run }: { run?: StepRun }) {
  if (!run) return <span className="text-xs text-faint">Not run yet</span>;
  const explorer = unichainSepolia.blockExplorers.default.url;
  return (
    <span
      className={cn(
        "inline-flex items-start gap-1.5 text-xs",
        run.state === "running" ? "text-accent-ink" : run.state === "done" ? "text-active" : "text-partial",
      )}
      role="status"
    >
      {run.state === "running" ? <Loader2 className="mt-px size-3.5 shrink-0 animate-spin" /> : run.state === "done" ? <Check className="mt-px size-3.5 shrink-0" /> : <X className="mt-px size-3.5 shrink-0" />}
      <span>
        {run.message}
        {run.hash ? (
          <a href={`${explorer}/tx/${run.hash}`} target="_blank" rel="noopener noreferrer" className="ml-1.5 text-faint hover:text-text">
            ↗
          </a>
        ) : null}
      </span>
    </span>
  );
}

function KeeperStep({
  n,
  title,
  calls,
  effect,
  run,
  children,
}: {
  n: string;
  title: string;
  calls: React.ReactNode;
  effect: React.ReactNode;
  run?: StepRun;
  children: React.ReactNode;
}) {
  return (
    <li className={cn("rounded-xl border px-4 py-4 transition-colors", run?.state === "running" ? "border-accent/40 bg-accent/[0.06]" : run?.state === "done" ? "border-active/20" : "border-line")}>
      <div className="flex items-start gap-3">
        <span className="tnum grid size-6 shrink-0 place-items-center rounded-full bg-raised text-xs font-medium text-muted">{n}</span>
        <div className="min-w-0 flex-1">
          <p className="text-sm font-medium">{title}</p>
          <p className="tnum mt-1 text-[0.72rem] leading-relaxed text-muted">{calls}</p>
          <p className="mt-1 text-xs leading-relaxed text-faint">{effect}</p>
          <div className="mt-3 flex flex-wrap items-center gap-2">{children}</div>
          <div className="mt-2">
            <RunStatus run={run} />
          </div>
        </div>
      </div>
    </li>
  );
}

const L = ({ href, children }: { href: string; children: React.ReactNode }) => (
  <Link href={href} className="text-accent-ink hover:underline">
    {children}
  </Link>
);

export function OperatorScreen() {
  const op = useOperator();
  const o = useOracle();
  const [customBps, setCustomBps] = useState("25");
  const busy = op.playing !== null || Object.values(op.runs).some((r) => r.state === "running");
  const btn = (id: string, action: OperatorAction, label: string, body?: Record<string, unknown>, variant: "primary" | "secondary" = "secondary") => (
    <Button key={id} size="sm" variant={variant} disabled={busy || (!IS_FIXTURE && op.server?.ok !== true)} onClick={() => void op.run(id, action, body, label)}>
      {label}
    </Button>
  );

  const age = IS_FIXTURE ? o.ageSeconds : op.server?.oracleAgeSeconds ?? o.ageSeconds;
  const nearStale = !IS_FIXTURE && age !== undefined && age > AGE_WARN_S;
  const held = o.heldSince !== undefined && o.heldSince > 0n;
  const step = op.currentStep;
  const stepInfo = step ? DEMO_STEPS[step - 1] : undefined;
  const lastRun = (prefix: string) =>
    Object.entries(op.runs)
      .filter(([k]) => k.startsWith(prefix))
      .sort((a, b) => b[1].at - a[1].at)[0]?.[1];

  return (
    <div className="space-y-6">
      <PageHeader
        title="Demo operator"
        description="Runs the keeper side of the 8-step demo: signed prices, deploys, the trader's swaps, re-centres and hedge reports. Each step says what it calls and where to look for its effect."
        actions={
          <>
            <span className="inline-flex items-center gap-1.5 rounded-full border border-dashed border-partial/50 bg-partial/10 px-3 py-1 text-xs font-medium text-partial">
              <TriangleAlert className="size-3.5" /> Demo network only
            </span>
            <SourceNote />
          </>
        }
      />

      {!IS_FIXTURE && op.server && !op.server.ok ? (
        <p role="status" className="rounded-2xl border border-lapsed/40 bg-lapsed/10 px-5 py-4 text-sm text-lapsed">
          {op.server.error ?? "The operator routes are unavailable."}
        </p>
      ) : null}
      {nearStale ? (
        <div role="status" className="flex items-start gap-3 rounded-2xl border border-partial/40 bg-partial/10 px-5 py-4">
          <AlertTriangle className="mt-0.5 size-5 shrink-0 text-partial" />
          <p className="text-sm leading-relaxed text-partial">
            The oracle is {age} s old. Past {MAX_ORACLE_AGE_S} s swaps fall back to the base fee and NAV pauses: push a price (follow pool keeps
            it where it is).
          </p>
        </div>
      ) : null}

      <div className="grid grid-cols-2 gap-x-6 gap-y-5 rounded-2xl border border-line bg-panel p-5 lg:grid-cols-4">
        <div>
          <p className="text-[0.75rem] text-muted">Current step</p>
          <p className="readout mt-1.5 text-[1.375rem]">{step ? `${step} of 8` : step === 0 ? "Before step 1" : "—"}</p>
          <p className="mt-1 text-[0.6875rem] text-faint">{stepInfo?.title ?? (IS_FIXTURE ? "Empty vault" : "No step run from this page yet")}</p>
        </div>
        <div>
          <p className="text-[0.75rem] text-muted">Since the last oracle push</p>
          <p className={cn("readout mt-1.5 text-[1.375rem]", age !== undefined && age > MAX_ORACLE_AGE_S ? "text-lapsed" : nearStale && "text-partial")}>
            {age !== undefined ? formatAge(age) : "…"}
          </p>
          <p className="mt-1 text-[0.6875rem] text-faint">Stale after {MAX_ORACLE_AGE_S} s{held ? " · an update is held" : ""}</p>
        </div>
        <div>
          <p className="text-[0.75rem] text-muted">Runs on</p>
          <p className="readout mt-1.5 text-[1.375rem]">{IS_FIXTURE ? "Demo world" : op.server?.chainId ? `Chain ${op.server.chainId}` : "…"}</p>
          <p className="mt-1 text-[0.6875rem] text-faint">
            {IS_FIXTURE ? "In this browser; every screen follows" : "Server-side keeper; nothing is signed in the browser"}
          </p>
        </div>
        <div>
          <p className="text-[0.75rem] text-muted">Keys</p>
          <p className="readout mt-1.5 text-[1.375rem]">{IS_FIXTURE ? "None" : op.server?.ok ? `${op.server.signerKeys ?? 0} of 3 signers` : "—"}</p>
          <p className="tnum mt-1 truncate text-[0.6875rem] text-faint">
            {IS_FIXTURE ? "Simulated signatures" : op.server?.keeper ? `Keeper ${op.server.keeper.slice(0, 6)}…${op.server.keeper.slice(-4)}` : "Keeper key not set"}
          </p>
        </div>
      </div>

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.35fr)_minmax(0,1fr)]">
        <Panel title="Keeper steps" aside={<span className="text-xs text-muted">in the order of the demo</span>}>
          <ol className="space-y-3">
            <KeeperStep
              n="2"
              title="Deploy idle USDC"
              calls={<>StrategyManager.deployIdle(minAmountOut 0, swapData 0x, deadline now + 60)</>}
              effect={
                <>
                  Idle USDC above the 15% buffer goes into the range. <L href="/strategy">Strategy</L>: buffer and range; <L href="/hedge">Hedge</L>: book delta.
                </>
              }
              run={op.runs["deploy"]}
            >
              {btn("deploy", "deploy-idle", "Deploy idle", undefined, "primary")}
            </KeeperStep>

            <KeeperStep
              n="3"
              title="Push a signed price"
              calls={<>PriceOracle.hashUpdate → 2 of 3 EIP-712 signatures, sorted by signer → PriceOracle.update</>}
              effect={
                <>
                  A move over 5 bps opens the 12 s surcharge window (<L href="/swap">Swap</L>, <L href="/flow">Fees</L>) and resets the age (
                  <L href="/safety">Safety</L>). A jump over 150 bps + 5 bps/s is held and pauses NAV.
                </>
              }
              run={lastRun("push")}
            >
              {btn("push-up", "push-price", "+7 bps up", { mode: "up" }, "primary")}
              {btn("push-down", "push-price", "−7 bps down", { mode: "down" })}
              {btn("push-follow", "push-price", "Follow pool", { mode: "follow" })}
              <span className="inline-flex items-center gap-1.5">
                <input
                  aria-label="Custom move in bps (negative for down)"
                  inputMode="numeric"
                  value={customBps}
                  onChange={(e) => /^-?\d{0,4}$/.test(e.target.value) && setCustomBps(e.target.value)}
                  className="tnum h-8 w-16 rounded-full border border-line-strong bg-ink/70 px-3 text-xs outline-none focus:border-accent"
                />
                {btn("push-custom", "push-price", `${Number(customBps) > 0 ? "+" : ""}${customBps || 0} bps`, { mode: "custom", bps: Number(customBps) })}
              </span>
            </KeeperStep>

            <KeeperStep
              n="4"
              title="Trader swaps"
              calls={<>PoolSwapTest.swap from the keeper account (exact input; test USDC minted if needed)</>}
              effect={
                <>
                  Each swap emits SwapClassified (<L href="/flow">Fees</L>) and, when the gap leaves the band, a hedge intent (<L href="/hedge">Hedge</L>).
                </>
              }
              run={lastRun("swap")}
            >
              {IS_FIXTURE ? (
                <span className="text-xs text-faint">
                  In the demo world, trade on the <L href="/swap">Swap</L> page.
                </span>
              ) : (
                <>
                  {btn("swap-buy", "swap", "Buy ETH · 2,000 USDC", { preset: "buy2000" })}
                  {btn("swap-sell", "swap", "Sell 0.5 ETH", { preset: "sell0.5" })}
                  {btn("swap-small", "swap", "Sell 0.01 ETH", { preset: "sell0.01" })}
                </>
              )}
            </KeeperStep>

            <KeeperStep
              n="6"
              title="Report the hedge: short the gap"
              calls={<>MockHedgeReporter.report(position = hedge − gap, nonce + 1) → RiskEngine.setHedgePosition</>}
              effect={
                <>
                  The gap returns to about zero (<L href="/hedge">Hedge</L>). Hedge equity is shown next to NAV, not added to it.
                </>
              }
              run={op.runs["hedge"]}
            >
              {btn("hedge", "report-hedge", "Report hedge", undefined, "primary")}
            </KeeperStep>

            <KeeperStep
              n="7a"
              title="Move the price out of range"
              calls={<>PoolSwapTest.swap: a large buy with the price limit one tick spacing above the range</>}
              effect={
                <>
                  OutOfRange and shouldRecentre() = yes (<L href="/strategy">Strategy</L>); the pool leaves the oracle, so the NAV guard pauses deposits (
                  <L href="/safety">Safety</L>) until the oracle follows.
                </>
              }
              run={op.runs["out"]}
            >
              {btn("out", "out-of-range", "Push out of range", undefined, "primary")}
            </KeeperStep>

            <KeeperStep
              n="7b"
              title="Re-centre"
              calls={<>StrategyManager.shouldRecentre → recentre(minAmountOut 0, swapData 0x, deadline now + 60)</>}
              effect={
                <>
                  A new range around the oracle price (<L href="/strategy">Strategy</L>) and a hedge intent from the strategy (<L href="/hedge">Hedge</L>). Push
                  &quot;follow pool&quot; first so the oracle has caught up.
                </>
              }
              run={op.runs["recentre"]}
            >
              {btn("recentre", "recentre", "Re-centre", undefined, "primary")}
            </KeeperStep>
          </ol>
        </Panel>

        <div className="space-y-6">
          <Panel
            title="Play all"
            aside={
              op.playing !== null ? (
                <Button size="sm" variant="warning" onClick={op.stopPlay}>
                  <Square className="size-3.5" /> Stop
                </Button>
              ) : (
                <Button size="sm" variant="primary" onClick={() => void op.playAll()} disabled={busy || (!IS_FIXTURE && op.server?.ok !== true)}>
                  <Play className="size-3.5" /> Play all
                </Button>
              )
            }
          >
            <p className="text-xs leading-relaxed text-faint">
              {IS_FIXTURE
                ? "Rebuilds the demo world from an empty vault and replays the lifecycle run, one step every 2.5 s."
                : "Runs the keeper side in order with a 2.5 s pause: deploy, +7 bps, two swaps, hedge, a small swap, out of range, follow pool, re-centre. Deposit and redeem from your wallet on the Vault page."}
            </p>
            <ol className="mt-4 space-y-1.5">
              {DEMO_STEPS.map((s) => {
                const current = op.playing === s.n || (op.playing === null && step === s.n);
                const done = step !== null && step !== undefined && s.n < step;
                return (
                  <li
                    key={s.n}
                    className={cn(
                      "flex items-center gap-3 rounded-xl border px-3 py-2 transition-colors",
                      current ? "border-accent/40 bg-accent/[0.06]" : done ? "border-active/20" : "border-line",
                    )}
                  >
                    <span
                      className={cn(
                        "grid size-6 shrink-0 place-items-center rounded-full text-xs font-medium",
                        done ? "bg-active/15 text-active" : current ? "bg-accent text-on-accent" : "bg-raised text-faint",
                      )}
                    >
                      {done ? <Check className="size-3.5" /> : current && op.playing !== null ? <Loader2 className="size-3.5 animate-spin" /> : s.n}
                    </span>
                    <span className="min-w-0 flex-1">
                      <span className={cn("block text-[0.8125rem]", done ? "text-muted" : "text-text")}>{s.title}</span>
                      <span className="block text-[0.68rem] text-faint">{s.who}</span>
                    </span>
                  </li>
                );
              })}
            </ol>
          </Panel>

          <Panel title="Operator log" flush>
            {op.log.length === 0 ? (
              <p className="flex items-center gap-2 p-4 text-sm text-muted sm:p-5">
                <CircleDashed className="size-4" /> Nothing run yet.
              </p>
            ) : (
              <ol className="max-h-[22rem] overflow-y-auto">
                {op.log.map((l) => (
                  <li key={l.id} className="flex items-baseline gap-3 border-b border-line px-5 py-2.5 text-[0.8125rem] last:border-none">
                    <span className="tnum w-16 shrink-0 text-[0.7rem] text-faint">{new Date(l.at).toLocaleTimeString("en-US", { hour12: false })}</span>
                    <span className={cn("min-w-0 flex-1", l.tone === "error" ? "text-lapsed" : l.tone === "ok" ? "text-text" : "text-muted")}>{l.text}</span>
                  </li>
                ))}
              </ol>
            )}
          </Panel>
        </div>
      </div>
    </div>
  );
}
