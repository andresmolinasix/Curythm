"use client";

import { useReadContract } from "wagmi";
import { PRIMARY_POOL_ID, STATE_VIEW_ADDRESS } from "./addresses";
import { stateViewAbi } from "./abis";
import { sqrtPriceX96ToPrice } from "./poolMath";

/** Live slot0 of the primary ETH / USDC pool. */
export function usePoolState() {
  const { data, isLoading, isError, dataUpdatedAt } = useReadContract({
    address: STATE_VIEW_ADDRESS,
    abi: stateViewAbi,
    functionName: "getSlot0",
    args: [PRIMARY_POOL_ID],
    query: { refetchInterval: 6000 },
  });

  return {
    sqrtPriceX96: data?.[0],
    tick: data?.[1],
    lpFee: data?.[3],
    price: data ? sqrtPriceX96ToPrice(data[0]) : undefined,
    isLoading,
    isError,
    /** When the last read landed; changes on every successful poll. */
    updatedAt: dataUpdatedAt,
  };
}
