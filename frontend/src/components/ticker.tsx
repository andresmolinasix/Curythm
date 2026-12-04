"use client";

import Link from "next/link";
import { useBlockNumber, useReadContract } from "wagmi";
import { BrandMark } from "@/components/brand-mark";
import { WalletControl } from "@/components/wallet-control";
import { reservePoolAbi } from "@/lib/protocol/abis";
import { PRIMARY_POOL_ID, RESERVE_POOL_ADDRESS } from "@/lib/protocol/addresses";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatUsd } from "@/lib/protocol/depth";
import { formatUsdc } from "@/lib/protocol/format";
import { formatPrice } from "@/lib/protocol/poolMath";
import { usePoolState } from "@/lib/protocol/usePoolState";
import { useMarketDepth } from "@/lib/protocol/useLiveOption";
import { cn } from "@/lib/utils";

function Cell({ label, children, className }: { label: string; children: React.ReactNode; className?: string }) {
  return (
    <div className={cn("flex shrink-0 flex-col justify-center border-r border-line px-4 last:border-r-0", className)}>
      <span className="eyebrow leading-none">{label}</span>
      <span className="tnum mt-1.5 text-[0.78rem] leading-none text-text">{children}</span>
    </div>
  );
}

/** Live readings of the pool across the top of every page. */
export function Ticker() {
  const { price, lpFee, isError } = usePoolState();
  const depth = useMarketDepth();
  const { data: block } = useBlockNumber({ chainId: unichainSepolia.id, watch: true });
  const { data: reserve } = useReadContract({
    address: RESERVE_POOL_ADDRESS,
    abi: reservePoolAbi,
    functionName: "getReserveState",
    args: [PRIMARY_POOL_ID],
    query: { refetchInterval: 12_000 },
  });
  const available =
    reserve && reserve.totalReserve > reserve.pendingLiabilities ? reserve.totalReserve - reserve.pendingLiabilities : 0n;

  return (
    <header className="sticky top-0 z-30 flex h-14 items-stretch border-b border-line bg-ink/90 backdrop-blur-md">
      <Link href="/app" className="flex items-center border-r border-line px-4 md:hidden" aria-label="Overview">
        <BrandMark className="size-7" />
      </Link>

      <div className="flex min-w-0 flex-1 items-stretch overflow-x-auto [scrollbar-width:none]">
        <div className="flex shrink-0 items-center gap-2 border-r border-line px-4">
          <span className="rounded-md bg-lavender px-1.5 py-0.5 tnum text-[0.68rem] font-semibold text-graphite">ETH/USDC</span>
          <span className="tnum text-[0.68rem] text-faint">v4 · {lpFee !== undefined ? `${lpFee / 10000}%` : "…"}</span>
        </div>
        <Cell label="Price">{price !== undefined ? formatPrice(price) : "…"}</Cell>
        <Cell label="Live option">
          <Link href="/option" className="text-accent-ink hover:underline">
            {depth.data ? formatUsd(depth.data.optionValue) : "…"}
          </Link>
        </Cell>
        <Cell label="Reserve">{reserve ? formatUsdc(available) : "…"}</Cell>
        <Cell label="Block" className="min-w-[8.5rem]">
          <span className="inline-flex items-center gap-2">
            <span className="relative inline-flex size-2">
              <span className={cn("absolute inset-0 rounded-full", isError ? "bg-lapsed" : "bg-active")} />
              {block !== undefined ? (
                <span key={block.toString()} className="beat-ring absolute inset-0 rounded-full border border-active" aria-hidden />
              ) : null}
            </span>
            {block !== undefined ? block.toLocaleString("en-US") : "…"}
          </span>
        </Cell>
      </div>

      <div className="flex shrink-0 items-center border-l border-line px-3 sm:px-4">
        <WalletControl />
      </div>
    </header>
  );
}
