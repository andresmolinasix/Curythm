"use client";

import { useReadContract } from "wagmi";
import { Panel, Stat } from "@/components/ui";
import { reservePoolAbi } from "@/lib/protocol/abis";
import { PRIMARY_POOL_ID, RESERVE_POOL_ADDRESS } from "@/lib/protocol/addresses";
import { formatUsdc, formatWad, regimeLabel } from "@/lib/protocol/format";
import { cn } from "@/lib/utils";

const WAD = 10n ** 18n;

/** Solvency of the coverage reserve for the ETH / USDC pool. */
export function ReserveOverview({ className }: { className?: string }) {
  const { data: reserve, isLoading } = useReadContract({
    address: RESERVE_POOL_ADDRESS,
    abi: reservePoolAbi,
    functionName: "getReserveState",
    args: [PRIMARY_POOL_ID],
    query: { refetchInterval: 6000 },
  });
  const { data: regime } = useReadContract({
    address: RESERVE_POOL_ADDRESS,
    abi: reservePoolAbi,
    functionName: "regimeOf",
    args: [PRIMARY_POOL_ID],
    query: { refetchInterval: 6000 },
  });

  const total = reserve?.totalReserve ?? 0n;
  const owed = reserve?.pendingLiabilities ?? 0n;
  const available = total > owed ? total - owed : 0n;
  const thetaFull = reserve?.thetaFull ?? 0n;
  const fundedPct = thetaFull > 0n ? Number((available * 10000n) / thetaFull) / 100 : 0;
  const isMature = regime === 1;
  const dash = isLoading ? "…" : undefined;

  return (
    <Panel
      className={className}
      title="Coverage reserve"
      aside={
        <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", isMature ? "text-active" : "text-partial")}>
          <span className={cn("size-2 rounded-full", isMature ? "bg-active" : "bg-partial")} />
          {regimeLabel(regime ?? 0)} regime
        </span>
      }
    >
      <div className="grid grid-cols-2 gap-x-6 gap-y-5 xl:grid-cols-4">
        <Stat label="Available to pay claims" value={dash ?? formatUsdc(available)} hint={`${formatUsdc(total)} deposited`} />
        <Stat label="Claims owed" value={dash ?? formatUsdc(owed)} hint="Recorded, not yet paid" tone={owed > 0n ? "text-partial" : undefined} />
        <Stat label="Premium multiplier (α)" value={dash ?? formatWad(reserve?.alphaRate ?? WAD)} hint="1.000x is the base rate" />
        <Stat label="Market stress (λ)" value={dash ?? formatWad(reserve?.lambdaRate ?? WAD)} hint="Estimated from pool swaps" />
      </div>

      <div className="mt-5">
        <div className="mb-1.5 flex justify-between text-xs text-muted">
          <span>Funding toward full coverage</span>
          <span className="tnum">{fundedPct.toFixed(1)}%</span>
        </div>
        <div className="relative h-2 overflow-hidden rounded-full bg-line">
          <div
            className={cn("h-full rounded-full transition-[width] duration-700", isMature ? "bg-active" : "bg-gradient-to-r from-accent/60 to-accent")}
            style={{ width: `${Math.min(fundedPct, 100)}%` }}
          />
          {thetaFull > 0n ? (
            <span
              className="absolute inset-y-0 w-px bg-text/60"
              style={{ left: `${Math.min(Number(((reserve?.thetaMin ?? 0n) * 10000n) / thetaFull) / 100, 100)}%` }}
              title="Minimum funding level"
            />
          ) : null}
        </div>
        <p className="tnum mt-1.5 text-[0.7rem] text-faint">
          min {formatUsdc(reserve?.thetaMin ?? 0n)} · full {formatUsdc(thetaFull)}
        </p>
      </div>
    </Panel>
  );
}
