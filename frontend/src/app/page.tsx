"use client";

import Link from "next/link";
import { ArrowRight } from "lucide-react";
import { useAccount } from "wagmi";
import { BRAND } from "@/config/brand";
import { ActivityFeed } from "@/components/activity-feed";
import { PositionCard } from "@/components/position-card";
import { ReserveOverview } from "@/components/reserve-overview";
import { Button } from "@/components/ui";
import { formatPrice } from "@/lib/protocol/poolMath";
import { usePoolState } from "@/lib/protocol/usePoolState";
import { usePositions } from "@/lib/protocol/usePositions";

export default function OverviewPage() {
  const { isConnected } = useAccount();
  const { price, tick, lpFee } = usePoolState();
  const { positions } = usePositions();

  return (
    <div className="space-y-6">
      <section className="flex flex-col gap-6 border-b border-line pb-8 md:flex-row md:items-end md:justify-between">
        <div className="max-w-2xl">
          <p className="text-sm text-muted">{BRAND.name} · Unichain Sepolia</p>
          <h1 className="mt-2 font-display text-4xl font-semibold tracking-tight sm:text-5xl">
            ETH / USDC, with impermanent loss covered
          </h1>
          <p className="mt-3 text-muted">
            Provide liquidity to the Uniswap v4 pool and enroll the position in coverage. A small premium funds a
            reserve that pays out when the price moves against your range.
          </p>
        </div>

        <div className="flex flex-col gap-4 md:items-end">
          <dl className="tnum flex gap-6 font-mono text-sm">
            <div>
              <dt className="text-xs text-muted">Pool price</dt>
              <dd className="mt-1">{price !== undefined ? formatPrice(price) : "…"}</dd>
            </div>
            <div>
              <dt className="text-xs text-muted">Tick</dt>
              <dd className="mt-1">{tick ?? "…"}</dd>
            </div>
            <div>
              <dt className="text-xs text-muted">Fee</dt>
              <dd className="mt-1">{lpFee !== undefined ? `${lpFee / 10000}%` : "…"}</dd>
            </div>
          </dl>
          <Link href="/open">
            <Button variant="primary" size="lg">
              Open a position <ArrowRight className="size-4" />
            </Button>
          </Link>
        </div>
      </section>

      <ReserveOverview />

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1fr)]">
        <div className="space-y-4">
          <div className="flex items-baseline justify-between">
            <h2 className="font-display text-xl font-semibold">{isConnected ? "Your positions" : "Positions"}</h2>
            <Link href="/positions" className="text-sm text-muted hover:text-text">
              See all
            </Link>
          </div>
          {positions.slice(0, 2).map((p) => (
            <PositionCard key={p.tokenId.toString()} position={p} showActions={false} />
          ))}
        </div>
        <ActivityFeed className="self-start" />
      </div>
    </div>
  );
}
