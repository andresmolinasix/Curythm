"use client";

import { useEffect, useRef, useState } from "react";
import type { Abi, Address, Hash } from "viem";
import { useWaitForTransactionReceipt } from "wagmi";
import { unichainSepolia } from "@/lib/protocol/chain";
import { useGuardedWrite } from "@/lib/protocol/useGuardedWrite";
import { IS_FIXTURE } from "./addresses";

export interface CuratedWriteParams {
  address: Address;
  abi: Abi;
  functionName: string;
  args?: readonly unknown[];
  value?: bigint;
}

type SimPhase = "idle" | "wallet" | "confirming" | "done";

/** Simulated wallet prompt and confirmation times (fixture mode). */
const WALLET_MS = 650;
const CONFIRM_MS = 1100;

/**
 * One write with the same status fields `TxStatus` reads, for both sources:
 * - chain: `useGuardedWrite` (network check, dry run, gas margin) and the receipt;
 * - fixture: a short "confirm in wallet" → "waiting for confirmation" sequence,
 *   then `simulate()` updates the local fixture world.
 * `onConfirmed` runs once the write lands (both sources), e.g. to refetch reads.
 */
export function useCuratedWrite() {
  const guarded = useGuardedWrite();
  const receipt = useWaitForTransactionReceipt({ hash: guarded.data, chainId: unichainSepolia.id });
  const [phase, setPhase] = useState<SimPhase>("idle");
  const timers = useRef<ReturnType<typeof setTimeout>[]>([]);
  const confirmed = useRef<(() => void) | undefined>(undefined);

  useEffect(() => {
    const pending = timers.current;
    return () => pending.forEach(clearTimeout);
  }, []);

  // Chain mode: run the follow-up once the receipt lands.
  useEffect(() => {
    if (receipt.isSuccess && receipt.data?.status === "success") confirmed.current?.();
  }, [receipt.isSuccess, receipt.data]);

  const run = ({
    chain,
    simulate,
    onConfirmed,
  }: {
    chain: CuratedWriteParams;
    simulate: () => void;
    onConfirmed?: () => void;
  }) => {
    confirmed.current = onConfirmed;
    if (!IS_FIXTURE) {
      guarded.writeContract({ ...chain, chainId: unichainSepolia.id });
      return;
    }
    timers.current.forEach(clearTimeout);
    setPhase("wallet");
    timers.current = [
      setTimeout(() => setPhase("confirming"), WALLET_MS),
      setTimeout(() => {
        simulate();
        onConfirmed?.();
        setPhase("done");
      }, WALLET_MS + CONFIRM_MS),
    ];
  };

  const reset = () => {
    timers.current.forEach(clearTimeout);
    setPhase("idle");
    guarded.reset();
  };

  if (IS_FIXTURE) {
    return {
      run,
      reset,
      isPending: phase === "wallet",
      isConfirming: phase === "confirming",
      isSuccess: phase === "done",
      hash: undefined as Hash | undefined,
      error: undefined as unknown,
      busy: phase === "wallet" || phase === "confirming",
    };
  }

  const reverted = receipt.data?.status === "reverted" ? new Error("The transaction reverted.") : undefined;
  return {
    run,
    reset,
    isPending: guarded.isPending,
    isConfirming: receipt.isLoading,
    isSuccess: receipt.isSuccess && !reverted,
    hash: guarded.data,
    error: (guarded.error ?? receipt.error ?? reverted) as unknown,
    busy: guarded.isPending || receipt.isLoading,
  };
}
