"use client";

import Image from "next/image";
import { Check, FlaskConical, ShieldAlert } from "lucide-react";
import { Panel } from "@/components/ui";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { ALERT, alertText, formatInt, formatShares, formatSignedEth, formatSignedUsdc } from "@/lib/curated/math";
import type { ActivityEntry, CuratedEvent } from "@/lib/curated/types";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatEth, formatUsdc } from "@/lib/protocol/format";
import { formatPrice, tickToPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

/** Amount box in the style of the reference `/open` inputs, with optional quick picks under it. */
export function AmountField({
  label,
  symbol,
  icon,
  value,
  onChange,
  hint,
  invalid,
  decimals = 6,
  disabled,
}: {
  label: string;
  symbol: string;
  icon?: string;
  value: string;
  onChange: (value: string) => void;
  hint?: React.ReactNode;
  invalid?: boolean;
  decimals?: number;
  disabled?: boolean;
}) {
  return (
    <div
      className={cn(
        "rounded-xl border bg-ink/70 px-4 py-3 transition-colors focus-within:border-accent focus-within:bg-ink",
        invalid ? "border-lapsed/60" : "border-line-strong hover:border-line-strong/80",
        disabled && "opacity-60",
      )}
    >
      <div className="flex items-center gap-3">
        <input
          aria-label={label}
          inputMode="decimal"
          value={value}
          placeholder="0"
          disabled={disabled}
          onChange={(e) => {
            const v = e.target.value.replace(",", ".");
            const [, frac = ""] = v.split(".");
            if (/^\d*\.?\d*$/.test(v) && frac.length <= decimals) onChange(v);
          }}
          className="readout min-w-0 flex-1 bg-transparent text-[1.75rem] outline-none placeholder:text-faint disabled:cursor-not-allowed"
        />
        <span className="flex shrink-0 items-center gap-2 rounded-full bg-raised py-1 pl-1 pr-3 text-sm font-medium">
          {icon ? <Image src={icon} alt="" width={22} height={22} className="rounded-full" /> : <span className="size-1" />}
          {symbol}
        </span>
      </div>
      <p className={cn("tnum mt-1 text-right text-xs", invalid ? "text-lapsed" : "text-faint")}>{hint ?? " "}</p>
    </div>
  );
}

/** A numbered transaction step, as on the reference `/open` page. */
export function Step({
  n,
  title,
  done,
  current,
  action,
  status,
}: {
  n: number;
  title: string;
  done: boolean;
  current: boolean;
  action?: React.ReactNode;
  status?: React.ReactNode;
}) {
  return (
    <li
      className={cn(
        "rounded-xl border px-4 py-3 transition-colors",
        current ? "border-accent/40 bg-accent/[0.06]" : done ? "border-active/20" : "border-line",
      )}
    >
      <div className="flex items-center gap-3">
        <span
          className={cn(
            "grid size-6 shrink-0 place-items-center rounded-full text-xs font-medium",
            done ? "bg-active/15 text-active" : current ? "bg-accent text-on-accent" : "bg-raised text-faint",
          )}
        >
          {done ? <Check className="size-3.5" /> : n}
        </span>
        <span className={cn("flex-1 text-sm", done ? "text-muted" : "text-text")}>{title}</span>
        {current && action ? action : null}
      </div>
      {status ? <div className="mt-2 pl-9 empty:hidden">{status}</div> : null}
    </li>
  );
}

/** The NAV guard tripped: NAV-priced actions pause until the oracle and the pool agree again. Not an error. */
export function GuardNotice({ what }: { what: string }) {
  return (
    <div role="status" className="rise flex items-start gap-3 rounded-2xl border border-partial/40 bg-partial/10 px-5 py-4">
      <ShieldAlert className="mt-0.5 size-5 shrink-0 text-partial" />
      <div>
        <p className="text-sm font-medium text-partial">Paused by the price safety guard</p>
        <p className="mt-1 text-sm leading-relaxed text-muted">
          The oracle price is stale, an oracle update is held by the change bound, or the pool price is too far from
          the oracle, so the vault can&apos;t value its holdings right now. {what} It resumes on its own once the next oracle update brings the two prices back together; your
          shares are unaffected.
        </p>
      </div>
    </div>
  );
}

/** Small pill saying where the numbers come from. */
export function SourceNote() {
  if (!IS_FIXTURE) return null;
  return (
    <span className="inline-flex items-center gap-1.5 rounded-full border border-line px-3 py-1 text-xs text-muted">
      <FlaskConical className="size-3.5 text-accent-ink" /> Demo data from the lifecycle run
    </span>
  );
}

const range = (lo: number, hi: number) => `${formatPrice(tickToPrice(lo))} – ${formatPrice(tickToPrice(hi))}`;

/** One line of plain words per event. */
export function describeEvent(e: CuratedEvent): { text: string; tone?: string } {
  switch (e.kind) {
    case "Deposit":
      return { text: `Deposited ${formatUsdc(e.assets)} → ${formatShares(e.shares)} shares`, tone: "text-accent-ink" };
    case "Withdraw":
      return { text: `Redeemed ${formatShares(e.shares)} shares → ${formatUsdc(e.assets)} paid from the buffer`, tone: "text-active" };
    case "DepositReceived":
      return { text: `Strategy received ${formatUsdc(e.assets)}; it stays idle until the keeper deploys it` };
    case "IdleDeployed":
      return {
        text: `Deployed ${formatUsdc(e.usdcIn)} of idle USDC · bought ${formatEth(e.ethBought)} ETH · liquidity +${formatInt(e.liquidityAdded)}`,
        tone: "text-accent-ink",
      };
    case "OutOfRange":
      return {
        text: `Price left the range at ${formatPrice(tickToPrice(e.tick))} (tick ${e.tick.toLocaleString("en-US")}; range ${range(e.tickLower, e.tickUpper)})`,
        tone: "text-partial",
      };
    case "Recentred":
      return {
        text: `Re-centred ${range(e.oldTickLower, e.oldTickUpper)} → ${range(e.newTickLower, e.newTickUpper)} · swapped ${formatUsdc(e.swapAmountIn)} for ${formatEth(e.swapAmountOut)} ETH on the external venue`,
        tone: "text-active",
      };
    case "SwapClassified": {
      const buy = !e.zeroForOne;
      return {
        text: `${buy ? "Bought" : "Sold"} ETH at ${(e.feePips / 10_000).toFixed(2)}%${e.flagged ? " (surcharged)" : ""}`,
        tone: e.flagged ? "text-partial" : undefined,
      };
    }
    case "Alert": {
      const a = alertText(e.code, e.value);
      return { text: `${a.title}: ${a.text}`, tone: e.code === ALERT.ORACLE_AGE || e.code === ALERT.POOL_ORACLE_DEVIATION ? "text-partial" : "text-lapsed" };
    }
    case "HedgeIntentRaised": {
      const i = e.intent;
      const abs = i.gap < 0n ? -i.gap : i.gap;
      return {
        text: `Hedge intent from the ${e.source === "hook" ? "hook after a swap" : "strategy after the re-centre"}: book Δ ${formatSignedEth(i.deltaBook)} ETH, hedge ${formatSignedEth(i.hedgePosition)}, gap ${formatSignedEth(i.gap)} vs band ±${formatEth(i.band, 3)} ETH`,
        tone: abs > i.band ? "text-partial" : "text-muted",
      };
    }
    case "HedgeReported":
      return {
        text: `Hedge report #${e.nonce.toString()}: perp ${formatSignedEth(e.position)} ETH · equity ${formatSignedUsdc(e.equityUsdc)} · margin ${formatUsdc(e.marginBalanceUsdc)} · funding ${formatUsdc(e.fundingPaidUsdc)}`,
        tone: "text-accent-ink",
      };
    case "HedgePositionSet":
      return { text: `RiskEngine hedge position set to ${formatSignedEth(e.hedgePosition)} ETH` };
    case "PriceUpdated":
      return {
        text: `Oracle price ${formatPrice(Number(e.price / 10n ** 14n) / 1e4)} · last move ${e.lastMoveDirection > 0n ? "+" : e.lastMoveDirection < 0n ? "−" : ""}${e.lastMoveSizeBps.toString()} bps · ${e.signerCount.toString()} signatures`,
        tone: "text-accent-ink",
      };
    case "UpdateHeld":
      return {
        text: `Update to ${formatPrice(Number(e.price / 10n ** 14n) / 1e4)} held: ${e.changeBps.toString()} bps change > ${e.allowedBps.toString()} bps allowed now`,
        tone: "text-partial",
      };
    case "SurchargePausedSet":
      return { text: e.paused ? "Guardian switched the surcharge off: every swap pays the base fee" : "Surcharge switched back on", tone: e.paused ? "text-partial" : "text-active" };
  }
}

/** Event list in the style of the reference event tape. */
export function ActivityList({
  title,
  entries,
  status,
  empty,
  className,
}: {
  title: string;
  entries: ActivityEntry[];
  status: "loading" | "live" | "error";
  empty: string;
  className?: string;
}) {
  const explorer = unichainSepolia.blockExplorers.default.url;
  return (
    <Panel
      className={className}
      title={title}
      flush
      aside={
        <span className="inline-flex items-center gap-1.5 text-xs text-muted">
          <span className={cn("size-1.5 rounded-full", status === "live" ? "live-dot bg-active" : status === "error" ? "bg-lapsed" : "bg-faint")} />
          {IS_FIXTURE ? "Demo run" : status === "live" ? "Live" : status === "error" ? "Can't reach the network" : "Loading"}
        </span>
      }
    >
      {entries.length === 0 ? (
        <p className="p-4 text-sm text-muted sm:p-5">{status === "loading" ? "Loading recent events…" : empty}</p>
      ) : (
        <ol className="max-h-[26rem] overflow-y-auto">
          {entries.map((entry) => {
            const d = describeEvent(entry.event);
            return (
              <li key={entry.key} className="flex items-baseline gap-3 border-b border-line px-5 py-2.5 text-[0.8125rem] last:border-none">
                <span className="tnum w-16 shrink-0 text-[0.7rem] text-faint" title={entry.label ? "Step of the demo run" : "Block number"}>
                  {entry.label ?? `#${entry.block.toString()}`}
                </span>
                <span className={cn("min-w-0 flex-1", d.tone ?? "text-text")}>{d.text}</span>
                {entry.hash ? (
                  <a
                    href={`${explorer}/tx/${entry.hash}`}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="shrink-0 text-xs text-faint hover:text-text"
                    aria-label="View transaction"
                  >
                    ↗
                  </a>
                ) : null}
              </li>
            );
          })}
        </ol>
      )}
    </Panel>
  );
}

