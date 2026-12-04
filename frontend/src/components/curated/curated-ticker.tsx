"use client";

import Link from "next/link";
import { FlaskConical } from "lucide-react";
import { BrandMark } from "@/components/brand-mark";
import { WalletControl } from "@/components/wallet-control";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { deviationBps, formatPips } from "@/lib/curated/math";
import { useFeeQuote } from "@/lib/curated/useFeeQuote";
import { useOracle } from "@/lib/curated/useOracle";
import { useVault } from "@/lib/curated/useVault";
import { formatUsdc } from "@/lib/protocol/format";
import { formatPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

function Cell({ label, children, className }: { label: string; children: React.ReactNode; className?: string }) {
  return (
    <div className={cn("flex shrink-0 flex-col justify-center border-r border-line px-4 last:border-r-0", className)}>
      <span className="eyebrow leading-none">{label}</span>
      <span className="tnum mt-1.5 text-[0.78rem] leading-none text-text">{children}</span>
    </div>
  );
}

/** Live readings across the top of every curated page: prices, NAV and the fee a swap pays now. */
export function CuratedTicker() {
  const { oraclePrice, poolPrice } = useOracle();
  const vault = useVault();
  const buy = useFeeQuote(false, -1n);
  const sell = useFeeQuote(true, -1n);
  const dev = oraclePrice && poolPrice ? deviationBps(poolPrice, oraclePrice) : undefined;
  const surcharged = (buy.quote?.reason ?? 0) === 1 || (sell.quote?.reason ?? 0) === 1;

  return (
    <header className="sticky top-0 z-30 flex h-14 items-stretch border-b border-line bg-ink/90 backdrop-blur-md">
      <Link href="/vault" className="flex items-center border-r border-line px-4 md:hidden" aria-label="Vault">
        <BrandMark className="size-7" />
      </Link>

      <div className="flex min-w-0 flex-1 items-stretch overflow-x-auto [scrollbar-width:none]">
        <div className="flex shrink-0 items-center gap-2 border-r border-line px-4">
          <span className="rounded-md bg-lavender px-1.5 py-0.5 tnum text-[0.68rem] font-semibold text-graphite">ETH/USDC</span>
          <span className="tnum text-[0.68rem] text-faint">v4 · dynamic fee</span>
        </div>
        <Cell label="Oracle">{oraclePrice !== undefined ? formatPrice(oraclePrice) : "…"}</Cell>
        <Cell label="Pool">
          {poolPrice !== undefined ? formatPrice(poolPrice) : "…"}
          {dev !== undefined ? <span className="ml-1.5 text-faint">{dev >= 0 ? "+" : ""}{dev.toFixed(1)} bps</span> : null}
        </Cell>
        <Cell label="Vault NAV">
          {vault.status === "guard" ? <span className="text-partial">Paused</span> : vault.totalAssets !== undefined ? formatUsdc(vault.totalAssets) : "…"}
        </Cell>
        <Cell label="Fee now · buy / sell" className="min-w-[9.5rem]">
          <Link href="/swap" className={cn("hover:underline", surcharged ? "text-partial" : "text-accent-ink")}>
            {buy.quote && sell.quote ? `${formatPips(buy.quote.feePips)} / ${formatPips(sell.quote.feePips)}` : "…"}
          </Link>
        </Cell>
      </div>

      <div className="flex shrink-0 items-center border-l border-line px-3 sm:px-4">
        {IS_FIXTURE ? (
          <span
            className="inline-flex h-9 items-center gap-2 rounded-full border border-line-strong bg-raised px-3.5 text-[0.8125rem] font-medium text-text"
            title="Fixture mode: numbers from the lifecycle run; writes are simulated in this browser"
          >
            <FlaskConical className="size-3.5 text-accent-ink" />
            <span className="hidden sm:inline">Demo wallet</span>
            <span className="sm:hidden">Demo</span>
          </span>
        ) : (
          <WalletControl />
        )}
      </div>
    </header>
  );
}
