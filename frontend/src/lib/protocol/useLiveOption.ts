"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef, useState } from "react";
import { usePublicClient } from "wagmi";
import { poolManagerAbi, stateViewAbi } from "./abis";
import { POOL_MANAGER_ADDRESS, PRIMARY_POOL_ID, PRIMARY_POOL_KEY, STATE_VIEW_ADDRESS } from "./addresses";
import { unichainSepolia } from "./chain";
import {
  MAX_TICK,
  MIN_TICK,
  bandAt,
  bandValueUsd,
  buildBands,
  type DepthBand,
  type InitializedTick,
} from "./depth";
import { sqrtPriceX96ToPrice } from "./poolMath";

const SPACING = PRIMARY_POOL_KEY.tickSpacing;
/** Bitmap words read on each side of the current price (one word = 256 × spacing ticks). */
const WORDS_EACH_SIDE = 12;
const DEPTH_KEY = ["market-depth", PRIMARY_POOL_ID] as const;

export interface MarketDepth {
  sqrtPriceX96: bigint;
  tick: number;
  price: number;
  activeLiquidity: bigint;
  bands: DepthBand[];
  activeBand: DepthBand | undefined;
  windowLower: number;
  windowUpper: number;
  /** USDC value of the liquidity in the active band: the live option's size. */
  optionValue: number;
}

/**
 * Live depth of the ETH / USDC pool, read from StateView: active liquidity,
 * the initialized ticks from the tick bitmap, and the bands between them.
 */
export function useMarketDepth() {
  const client = usePublicClient({ chainId: unichainSepolia.id });

  return useQuery({
    queryKey: DEPTH_KEY,
    enabled: Boolean(client),
    refetchInterval: 12_000,
    queryFn: async (): Promise<MarketDepth> => {
      if (!client) throw new Error("No network client");
      const view = { address: STATE_VIEW_ADDRESS, abi: stateViewAbi } as const;

      const [slot0, activeLiquidity] = await Promise.all([
        client.readContract({ ...view, functionName: "getSlot0", args: [PRIMARY_POOL_ID] }),
        client.readContract({ ...view, functionName: "getLiquidity", args: [PRIMARY_POOL_ID] }),
      ]);
      const [sqrtPriceX96, tick] = slot0;

      const word = Math.floor(tick / SPACING) >> 8;
      const words = Array.from({ length: WORDS_EACH_SIDE * 2 + 1 }, (_, i) => word - WORDS_EACH_SIDE + i);
      const bitmaps = await Promise.all(
        words.map((w) => client.readContract({ ...view, functionName: "getTickBitmap", args: [PRIMARY_POOL_ID, w] })),
      );

      const initialized: number[] = [];
      bitmaps.forEach((bitmap, i) => {
        if (bitmap === 0n) return;
        for (let bit = 0; bit < 256; bit++) {
          if ((bitmap >> BigInt(bit)) & 1n) initialized.push(((words[i] << 8) + bit) * SPACING);
        }
      });

      const nets = await Promise.all(
        initialized.map((t) => client.readContract({ ...view, functionName: "getTickLiquidity", args: [PRIMARY_POOL_ID, t] })),
      );
      const ticks: InitializedTick[] = initialized.map((t, i) => ({ tick: t, liquidityNet: nets[i][1] }));

      const windowLower = Math.max(MIN_TICK, (words[0] << 8) * SPACING);
      const windowUpper = Math.min(MAX_TICK, ((words[words.length - 1] + 1) << 8) * SPACING);
      const bands = buildBands(tick, activeLiquidity, ticks, windowLower, windowUpper);
      const activeBand = bandAt(bands, tick);

      return {
        sqrtPriceX96,
        tick,
        price: sqrtPriceX96ToPrice(sqrtPriceX96),
        activeLiquidity,
        bands,
        activeBand,
        windowLower,
        windowUpper,
        optionValue: activeBand ? bandValueUsd(activeLiquidity, sqrtPriceX96, activeBand.lower, activeBand.upper) : 0,
      };
    },
  });
}

// --- Resizes: one entry per swap ---------------------------------------------

const LOOKBACK_BLOCKS = 10_000n;
const CHUNK = 1_000n; // public RPC caps getLogs ranges at 1,000 blocks
const POLL_MS = 6_000;
const MAX_ENTRIES = 30;

export interface Resize {
  key: string;
  block: bigint;
  hash?: string;
  price: number;
  value: number;
  /** Change from the swap before it; undefined for the oldest one shown. */
  delta?: number;
  /** The price moved into a different band, so new liquidity now sizes the option. */
  newBand: boolean;
}

interface RawSwap {
  key: string;
  block: bigint;
  logIndex: number;
  hash?: string;
  sqrtPriceX96: bigint;
  liquidity: bigint;
  tick: number;
}

/**
 * Watches the pool's swaps. Each swap re-sizes the option from the liquidity
 * the swap left active, and triggers a fresh depth read.
 */
export function useOptionResizes(bands: DepthBand[] | undefined) {
  const client = usePublicClient({ chainId: unichainSepolia.id });
  const queryClient = useQueryClient();
  const [swaps, setSwaps] = useState<RawSwap[]>([]);
  const [status, setStatus] = useState<"loading" | "live" | "error">("loading");
  const fromBlock = useRef<bigint | undefined>(undefined);

  useEffect(() => {
    if (!client) return;
    let cancelled = false;

    const poll = async () => {
      try {
        const latest = await client.getBlockNumber();
        const start = fromBlock.current ?? (latest > LOOKBACK_BLOCKS ? latest - LOOKBACK_BLOCKS : 0n);
        if (start > latest) return;

        const found: RawSwap[] = [];
        for (let to = latest; to >= start; to -= CHUNK) {
          const from = to - CHUNK + 1n > start ? to - CHUNK + 1n : start;
          const logs = await client.getLogs({
            address: POOL_MANAGER_ADDRESS,
            event: poolManagerAbi[0],
            args: { id: PRIMARY_POOL_ID },
            fromBlock: from,
            toBlock: to,
          });
          for (const log of logs) {
            found.push({
              key: `${log.transactionHash}-${log.logIndex}`,
              block: log.blockNumber ?? 0n,
              logIndex: log.logIndex ?? 0,
              hash: log.transactionHash ?? undefined,
              sqrtPriceX96: log.args.sqrtPriceX96 ?? 0n,
              liquidity: log.args.liquidity ?? 0n,
              tick: log.args.tick ?? 0,
            });
          }
          if (from === start) break;
        }

        fromBlock.current = latest + 1n;
        if (cancelled) return;
        setStatus("live");
        if (found.length) {
          setSwaps((prev) => {
            const seen = new Set(prev.map((s) => s.key));
            return [...prev, ...found.filter((s) => !seen.has(s.key))]
              .sort((x, y) => (x.block === y.block ? x.logIndex - y.logIndex : x.block < y.block ? -1 : 1))
              .slice(-MAX_ENTRIES - 1);
          });
          queryClient.invalidateQueries({ queryKey: DEPTH_KEY });
        }
      } catch {
        if (!cancelled) setStatus((s) => (s === "loading" ? "error" : s));
      }
    };

    poll();
    const id = setInterval(poll, POLL_MS);
    return () => {
      cancelled = true;
      clearInterval(id);
    };
  }, [client, queryClient]);

  const resizes: Resize[] = [];
  let previous: { value: number; band?: DepthBand } | undefined;
  for (const swap of swaps) {
    const band = bands ? bandAt(bands, swap.tick) : undefined;
    const value = band ? bandValueUsd(swap.liquidity, swap.sqrtPriceX96, band.lower, band.upper) : 0;
    resizes.push({
      key: swap.key,
      block: swap.block,
      hash: swap.hash,
      price: sqrtPriceX96ToPrice(swap.sqrtPriceX96),
      value,
      delta: previous ? value - previous.value : undefined,
      newBand: Boolean(previous && band && previous.band && band.lower !== previous.band.lower),
    });
    previous = { value, band };
  }

  // Newest first; the extra oldest swap only served as the baseline for a delta.
  const shown = resizes.length > MAX_ENTRIES ? resizes.slice(1) : resizes;
  return { resizes: shown.reverse(), status };
}
