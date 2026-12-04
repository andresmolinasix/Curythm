"use client";

import type { AbiEvent } from "viem";
import { useAccount, useReadContract, useReadContracts } from "wagmi";
import { curatedVaultAbi, strategyManagerAbi, testUsdcAbi } from "./abis";
import { CURATED_ADDRESSES, IS_FIXTURE, ZERO_ADDRESS, isConfigured } from "./addresses";
import { maxRedeemFor, previewDeposit, previewRedeem } from "./math";
import { fixtureGuard, fixtureNavTotal, useFixture } from "./store";
import { useNow } from "./useClock";
import type { ActivityEntry, ReadStatus } from "./types";
import { useCuratedLogs } from "./useCuratedLogs";

export interface VaultView {
  /** "guard": `totalAssets()` reverted because the strategy's NAV guard tripped. */
  status: ReadStatus;
  /** `totalAssets()` = strategy NAV (USDC 1e6). Undefined while the guard trips. */
  totalAssets?: bigint;
  totalSupply?: bigint;
  depositCap?: bigint;
  depositsPaused?: boolean;
  bufferTargetBps?: bigint;
  /** `strategy.idleUsdc()`: the buffer that pays instant redemptions. */
  idleUsdc?: bigint;
  account: {
    /** Fixture mode: always a demo wallet. Chain mode: a connected wallet. */
    connected: boolean;
    shares: bigint;
    usdc: bigint;
    /** USDC allowance to the vault. */
    allowance: bigint;
    maxRedeem: bigint;
    maxWithdraw: bigint;
  };
  activity: ActivityEntry[];
  refetch: () => void;
}

const VAULT_EVENTS = curatedVaultAbi.filter((x): x is Extract<typeof x, { type: "event" }> => x.type === "event") as unknown as AbiEvent[];

/** The vault and the connected account's position in it. */
export function useVault(): VaultView {
  const { world } = useFixture();
  const now = useNow();
  const { address } = useAccount();
  const chain = !IS_FIXTURE && isConfigured("vault");
  const owner = address ?? ZERO_ADDRESS;
  const vault = { address: CURATED_ADDRESSES.vault, abi: curatedVaultAbi } as const;
  const usdc = { address: CURATED_ADDRESSES.usdc, abi: testUsdcAbi } as const;

  const reads = useReadContracts({
    allowFailure: true,
    contracts: [
      { ...vault, functionName: "totalAssets" },
      { ...vault, functionName: "totalSupply" },
      { ...vault, functionName: "depositCap" },
      { ...vault, functionName: "depositsPaused" },
      { ...vault, functionName: "bufferTargetBps" },
      { ...vault, functionName: "balanceOf", args: [owner] },
      { ...vault, functionName: "maxRedeem", args: [owner] },
      { ...vault, functionName: "maxWithdraw", args: [owner] },
      { address: CURATED_ADDRESSES.strategy, abi: strategyManagerAbi, functionName: "idleUsdc" },
      { ...usdc, functionName: "balanceOf", args: [owner] },
      { ...usdc, functionName: "allowance", args: [owner, CURATED_ADDRESSES.vault] },
    ],
    query: { enabled: chain, refetchInterval: 6000 },
  });
  const logs = useCuratedLogs(chain ? [CURATED_ADDRESSES.vault] : [], VAULT_EVENTS);

  if (IS_FIXTURE) {
    const w = world;
    const nav = fixtureNavTotal(w);
    const guard = fixtureGuard(w, now).tripped;
    const maxRedeem = guard ? 0n : maxRedeemFor(w.wallet.shares, w.idleUsdc, nav, w.totalSupply);
    const owed = previewRedeem(w.wallet.shares, nav, w.totalSupply);
    return {
      status: guard ? "guard" : "ready",
      totalAssets: guard ? undefined : nav,
      totalSupply: w.totalSupply,
      depositCap: w.depositCap,
      depositsPaused: w.depositsPaused,
      bufferTargetBps: w.bufferTargetBps,
      idleUsdc: w.idleUsdc,
      account: {
        connected: true,
        shares: w.wallet.shares,
        usdc: w.wallet.usdc,
        allowance: w.wallet.vaultAllowance,
        maxRedeem,
        maxWithdraw: guard ? 0n : owed < w.idleUsdc ? owed : w.idleUsdc,
      },
      activity: w.activity.filter((e) => e.event.kind === "Deposit" || e.event.kind === "Withdraw").reverse(),
      refetch: () => {},
    };
  }

  const d = reads.data;
  const ok = <T,>(i: number) => (d?.[i]?.status === "success" ? (d[i].result as T) : undefined);
  const totalAssets = ok<bigint>(0);
  const totalSupply = ok<bigint>(1);
  let status: ReadStatus = "loading";
  if (!chain) status = "error";
  else if (reads.isError) status = "error";
  else if (d) status = totalSupply === undefined ? "error" : totalAssets === undefined ? "guard" : "ready";

  return {
    status,
    totalAssets,
    totalSupply,
    depositCap: ok<bigint>(2),
    depositsPaused: ok<boolean>(3),
    bufferTargetBps: ok<bigint>(4),
    idleUsdc: ok<bigint>(8),
    account: {
      connected: Boolean(address),
      shares: ok<bigint>(5) ?? 0n,
      maxRedeem: ok<bigint>(6) ?? 0n,
      maxWithdraw: ok<bigint>(7) ?? 0n,
      usdc: ok<bigint>(9) ?? 0n,
      allowance: ok<bigint>(10) ?? 0n,
    },
    activity: logs.entries,
    refetch: () => void reads.refetch(),
  };
}

/**
 * `previewDeposit(assets)` or `previewRedeem(shares)`. Fixture mode uses the
 * vault's own formula (10 bps haircut against the caller); chain mode reads it.
 */
export function useVaultPreview(kind: "deposit" | "redeem", amount: bigint): bigint | undefined {
  const { world } = useFixture();
  const now = useNow();
  const chain = !IS_FIXTURE && isConfigured("vault");
  const read = useReadContract({
    address: CURATED_ADDRESSES.vault,
    abi: curatedVaultAbi,
    functionName: kind === "deposit" ? "previewDeposit" : "previewRedeem",
    args: [amount],
    query: { enabled: chain && amount > 0n, refetchInterval: 6000 },
  });
  if (amount === 0n) return 0n;
  if (IS_FIXTURE) {
    if (fixtureGuard(world, now).tripped) return undefined;
    const nav = fixtureNavTotal(world);
    return kind === "deposit" ? previewDeposit(amount, nav, world.totalSupply) : previewRedeem(amount, nav, world.totalSupply);
  }
  return read.data;
}
