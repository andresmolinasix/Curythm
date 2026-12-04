"use client";

import { ExternalLink, RefreshCw, ShieldCheck, X } from "lucide-react";
import { useEffect } from "react";
import { useReadContract, useWaitForTransactionReceipt } from "wagmi";
import { Button, Row } from "@/components/ui";
import { RangeStrip } from "@/components/range-strip";
import { TxStatus } from "@/components/tx-status";
import { WalletControl, useWalletReady } from "@/components/wallet-control";
import { coverageStyle } from "@/components/coverage";
import { coverageHookAbi, reservePoolAbi } from "@/lib/protocol/abis";
import {
  COVERAGE_HOOK_ADDRESS,
  RESERVE_POOL_ADDRESS,
  V4_POSITION_MANAGER_ADDRESS,
  computePositionId,
  type KnownPosition,
} from "@/lib/protocol/addresses";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatAddress, formatDivergence, formatUsdc, formatWadUsd } from "@/lib/protocol/format";
import { useGuardedWrite } from "@/lib/protocol/useGuardedWrite";
import { usePoolState } from "@/lib/protocol/usePoolState";
import { cn } from "@/lib/utils";

const ZERO_BYTES32 = `0x${"0".repeat(64)}`;

function formatDate(seconds: bigint | undefined) {
  if (!seconds) return "—";
  return new Date(Number(seconds) * 1000).toLocaleString(undefined, {
    dateStyle: "medium",
    timeStyle: "short",
  });
}

export function PositionCard({
  position,
  onRemove,
  showActions = true,
  compact = false,
}: {
  position: KnownPosition;
  onRemove?: () => void;
  showActions?: boolean;
  /** One-line row for lists in modules. */
  compact?: boolean;
}) {
  const positionId = computePositionId(position.tickLower, position.tickUpper, position.tokenId);
  const ready = useWalletReady();
  const { tick } = usePoolState();

  const positionRead = useReadContract({
    address: COVERAGE_HOOK_ADDRESS,
    abi: coverageHookAbi,
    functionName: "positionOf",
    args: [positionId],
    query: { refetchInterval: 6000 },
  });
  const divergenceRead = useReadContract({
    address: COVERAGE_HOOK_ADDRESS,
    abi: coverageHookAbi,
    functionName: "quoteDivergence",
    args: [positionId],
    query: { refetchInterval: 6000 },
  });
  const liabilityRead = useReadContract({
    address: RESERVE_POOL_ADDRESS,
    abi: reservePoolAbi,
    functionName: "liabilityOf",
    args: [positionId],
    query: { refetchInterval: 6000 },
  });

  const renew = useGuardedWrite();
  const poke = useGuardedWrite();
  const renewReceipt = useWaitForTransactionReceipt({ hash: renew.data, chainId: unichainSepolia.id });
  const pokeReceipt = useWaitForTransactionReceipt({ hash: poke.data, chainId: unichainSepolia.id });

  const confirmed = renewReceipt.isSuccess || pokeReceipt.isSuccess;
  useEffect(() => {
    if (!confirmed) return;
    positionRead.refetch();
    divergenceRead.refetch();
    liabilityRead.refetch();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [confirmed, renewReceipt.data, pokeReceipt.data]);

  const data = positionRead.data;
  const notRegistered = positionRead.isSuccess && (!data || data.poolId === ZERO_BYTES32);
  const isClosed = Boolean(data && data.poolId !== ZERO_BYTES32 && !data.open);
  const state = coverageStyle(data?.coverageState);
  const [divergence, downside] = divergenceRead.data ?? [0n, false];

  const write = (which: "renewCoverage" | "pokeDivergence") => {
    const target = which === "renewCoverage" ? renew : poke;
    target.writeContract({
      address: COVERAGE_HOOK_ADDRESS,
      abi: coverageHookAbi,
      functionName: which,
      args: [positionId],
      chainId: unichainSepolia.id,
    });
  };

  const busy =
    renew.isPending || poke.isPending || renewReceipt.isLoading || pokeReceipt.isLoading;
  const lastIsRenew = renew.submittedAt >= poke.submittedAt;
  const active = lastIsRenew ? { w: renew, r: renewReceipt } : { w: poke, r: pokeReceipt };

  if (compact) {
    const statusLabel = positionRead.isLoading
      ? "Reading…"
      : notRegistered
        ? "Not registered"
        : isClosed
          ? "Closed"
          : state.label;
    return (
      <div className="grid grid-cols-[minmax(0,1fr)_auto_auto] items-center gap-x-6 px-5 py-3">
        <div className="min-w-0">
          <p className="tnum text-[0.75rem]">
            #{position.tokenId.toString()} <span className="text-faint">ETH/USDC</span>
          </p>
          <p className={cn("mt-1 inline-flex items-center gap-1.5 text-xs", isClosed || notRegistered ? "text-muted" : state.text)}>
            <span className={cn("size-1.5 rounded-full", isClosed || notRegistered ? "bg-suspended" : state.dot)} />
            {statusLabel}
          </p>
        </div>
        <div className="text-right">
          <p className="eyebrow">IL now</p>
          <p className={cn("tnum mt-1  text-[0.78rem]", divergence > 0n && (downside ? "text-lapsed" : "text-active"))}>
            {formatDivergence(divergence, downside, 2)}
          </p>
        </div>
        <div className="text-right">
          <p className="eyebrow">Owed</p>
          <p className="tnum mt-1 text-[0.78rem]">{formatUsdc(liabilityRead.data ?? 0n)}</p>
        </div>
      </div>
    );
  }

  return (
    <article className={cn("surface rounded-2xl p-5 transition-colors sm:p-6", state.ring)}>
      <header className="flex items-start justify-between gap-3">
        <div>
          <p className="text-base font-semibold tracking-tight">
            ETH / USDC <span className="tnum text-sm font-normal text-muted">#{position.tokenId.toString()}</span>
          </p>
          <div className="mt-1.5 flex flex-wrap items-center gap-2 text-xs">
            {positionRead.isLoading ? (
              <span className="text-faint">Reading coverage…</span>
            ) : notRegistered ? (
              <span className="text-muted">Not registered with the hook</span>
            ) : (
              <span className={cn("inline-flex items-center gap-1.5 rounded-full border border-current/25 bg-current/[0.06] px-2 py-0.5 font-medium", isClosed ? "text-muted" : state.text)}>
                <span className={cn("size-1.5 rounded-full", isClosed ? "bg-suspended" : state.dot)} />
                {isClosed ? "Closed" : `Coverage ${state.label.toLowerCase()}`}
              </span>
            )}
            {data && data.registrant !== "0x0000000000000000000000000000000000000000" ? (
              <span className="text-faint">· payer {formatAddress(data.registrant)}</span>
            ) : null}
          </div>
        </div>
        <div className="flex items-center gap-1">
          <a
            href={`${unichainSepolia.blockExplorers.default.url}/token/${V4_POSITION_MANAGER_ADDRESS}?a=${position.tokenId}`}
            target="_blank"
            rel="noopener noreferrer"
            className="rounded-lg p-2 text-muted hover:bg-raised hover:text-text"
            aria-label="View position NFT on Uniscan"
          >
            <ExternalLink className="size-4" />
          </a>
          {onRemove ? (
            <button
              onClick={onRemove}
              className="rounded-lg p-2 text-muted hover:bg-raised hover:text-text"
              aria-label="Stop tracking this position"
            >
              <X className="size-4" />
            </button>
          ) : null}
        </div>
      </header>

      <div className="mt-5">
        <RangeStrip
          tickLower={position.tickLower}
          tickUpper={position.tickUpper}
          currentTick={tick}
          barClass={isClosed || notRegistered ? "bg-suspended" : state.bar}
        />
      </div>

      <dl className="mt-5 divide-y divide-line border-t border-line">
        <Row
          label="Impermanent loss now"
          value={
            <span className={cn(divergence > 0n && (downside ? "text-lapsed" : "text-active"))}>
              {formatDivergence(divergence, downside)}
            </span>
          }
        />
        <Row label="Coverage notional" value={formatWadUsd(data?.coverageNotional ?? 0n, 2)} />
        <Row label="Owed to you by the reserve" value={formatUsdc(liabilityRead.data ?? 0n)} />
        <Row label="Opened" value={formatDate(data?.openTs)} />
        <Row label="Premium paid through" value={formatDate(data?.paidThroughTs)} />
      </dl>

      {showActions && !notRegistered && !isClosed ? (
        <div className="mt-5 border-t border-line pt-5">
          {ready ? (
            <div className="flex flex-wrap gap-2">
              <Button
                size="sm"
                variant={data?.coverageState === 0 ? "secondary" : "primary"}
                onClick={() => write("renewCoverage")}
                disabled={busy}
                title="Pays the next premium and sets coverage back to Active"
              >
                <ShieldCheck className="size-3.5" /> Renew coverage
              </Button>
              <Button
                size="sm"
                variant="ghost"
                onClick={() => write("pokeDivergence")}
                disabled={busy}
                title="Records the impermanent loss at the current pool price. Coverage state does not change."
              >
                <RefreshCw className="size-3.5" /> Update IL on-chain
              </Button>
            </div>
          ) : (
            <WalletControl />
          )}
          <div className="mt-3">
            <TxStatus
              isPending={active.w.isPending}
              isConfirming={active.r.isLoading}
              isSuccess={active.r.isSuccess}
              hash={active.w.data}
              error={active.w.error ?? active.r.error}
              successText={lastIsRenew ? "Coverage renewed" : "Impermanent loss updated"}
            />
          </div>
        </div>
      ) : null}
    </article>
  );
}
