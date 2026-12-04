"use client";

import { useReadContract } from "wagmi";
import { sqrtPriceX96ToPrice } from "@/lib/protocol/poolMath";
import { curatedHookAbi, priceOracleAbi, stateViewAbi } from "./abis";
import { CURATED_ADDRESSES, IS_FIXTURE, isConfigured } from "./addresses";
import { oraclePriceToNumber } from "./math";
import { fixtureOracleAgeS, fixturePoolSlot0, useFixture } from "./store";
import type { OracleState } from "./types";
import { clockStartedAt, useNow } from "./useClock";

export interface OracleView {
  status: "loading" | "ready" | "error";
  /** `IPriceOracle.read()`. */
  oracle?: OracleState;
  /** USDC per ETH. */
  oraclePrice?: number;
  /** Pool slot0 (`StateView.getSlot0(poolId)`). */
  poolSqrtPriceX96?: bigint;
  poolTick?: number;
  poolPrice?: number;
  /** Clock time in seconds (0 during SSR), the reference for ages and countdowns. */
  nowSeconds: number;
  /** Seconds since the oracle's last accepted update. */
  ageSeconds?: number;
  /**
   * A4 `heldSince()` in seconds: 0 = nothing held. Undefined = not available (the deployed oracle predates A4, the
   * call reverted, or it is still loading).
   */
  heldSince?: bigint;
}

/** Oracle state and the pool price, from fixtures or the chain. */
export function useOracle(): OracleView {
  const { world } = useFixture();
  const now = useNow();
  const nowSeconds = Math.floor(now / 1000);

  const chain = !IS_FIXTURE;
  const oracleRead = useReadContract({
    address: CURATED_ADDRESSES.oracle,
    abi: priceOracleAbi,
    functionName: "read",
    query: { enabled: chain && isConfigured("oracle"), refetchInterval: 1000 },
  });
  const heldRead = useReadContract({
    address: CURATED_ADDRESSES.oracle,
    abi: priceOracleAbi,
    functionName: "heldSince",
    query: { enabled: chain && isConfigured("oracle"), refetchInterval: 2000, retry: false },
  });
  const poolIdRead = useReadContract({
    address: CURATED_ADDRESSES.hook,
    abi: curatedHookAbi,
    functionName: "poolId",
    query: { enabled: chain && isConfigured("hook"), staleTime: Infinity },
  });
  const slot0 = useReadContract({
    address: CURATED_ADDRESSES.stateView,
    abi: stateViewAbi,
    functionName: "getSlot0",
    args: poolIdRead.data ? [poolIdRead.data] : undefined,
    query: { enabled: chain && isConfigured("stateView") && Boolean(poolIdRead.data), refetchInterval: 2000 },
  });

  if (IS_FIXTURE) {
    if (now === 0) return { status: "loading", nowSeconds };
    const moveAtMs = world.lastMoveAtMs ?? clockStartedAt() - 4000;
    const ageSeconds = fixtureOracleAgeS(world, now);
    const slot0 = fixturePoolSlot0(world);
    const oracle: OracleState = {
      price: world.oraclePrice,
      sqrtPriceX96: world.poolSqrtPriceX96,
      timestamp: BigInt(nowSeconds - ageSeconds), // the signers push every second unless the demo stops them
      lastMove: {
        timestamp: BigInt(Math.floor(moveAtMs / 1000)),
        direction: world.moveDirection,
        sizeBps: world.moveSizeBps,
      },
    };
    return {
      status: "ready",
      oracle,
      oraclePrice: oraclePriceToNumber(world.oraclePrice),
      poolSqrtPriceX96: slot0.sqrtPriceX96,
      poolTick: slot0.tick,
      poolPrice: sqrtPriceX96ToPrice(slot0.sqrtPriceX96),
      nowSeconds,
      ageSeconds,
      heldSince: world.held ? BigInt(Math.floor(world.held.sinceMs / 1000)) : 0n,
    };
  }

  const oracle = oracleRead.data;
  return {
    status: oracleRead.isError ? "error" : oracle ? "ready" : "loading",
    oracle,
    oraclePrice: oracle ? oraclePriceToNumber(oracle.price) : undefined,
    poolSqrtPriceX96: slot0.data?.[0],
    poolTick: slot0.data?.[1],
    poolPrice: slot0.data ? sqrtPriceX96ToPrice(slot0.data[0]) : undefined,
    nowSeconds,
    ageSeconds: oracle && oracle.timestamp > 0n && nowSeconds ? Math.max(0, nowSeconds - Number(oracle.timestamp)) : undefined,
    heldSince: heldRead.isSuccess ? heldRead.data : undefined,
  };
}
