"use client";

import { useState } from "react";
import type { Abi, Address } from "viem";
import { useAccount, usePublicClient, useWriteContract } from "wagmi";
import { unichainSepolia } from "./chain";
import { useEnsureUnichainSepolia } from "./useEnsureChain";
import { errorMessage } from "@/lib/utils";

/** What the pages pass in: a plain contract call. Typed loosely so one hook serves every ABI. */
interface WriteParams {
  address: Address;
  abi: Abi;
  functionName: string;
  args?: readonly unknown[];
  value?: bigint;
  chainId?: number;
}

/** Raised when the dry run fails, so MetaMask is never opened for a transaction that would revert. */
export class WouldFailError extends Error {
  constructor(cause: unknown) {
    super(`This transaction would fail, so MetaMask wasn't opened. ${errorMessage(cause)}`);
  }
}

/**
 * `useWriteContract` with the same safety steps before every signature:
 * 1. make sure MetaMask is on Unichain Sepolia (adding the network if needed),
 * 2. simulate the call; if it would revert, show why and stop,
 * 3. estimate gas and send it with a 30% margin, since swaps in the same block
 *    can move the price and make the call cross more ticks than estimated.
 * Returns the same fields the pages already read (`data`, `isPending`, `error`, …).
 */
export function useGuardedWrite() {
  const write = useWriteContract();
  const client = usePublicClient({ chainId: unichainSepolia.id });
  const { address } = useAccount();
  const ensureChain = useEnsureUnichainSepolia();
  const [checking, setChecking] = useState(false);
  const [guardError, setGuardError] = useState<unknown>(null);

  const writeContract = async (params: WriteParams) => {
    setGuardError(null);
    write.reset();
    if (!client || !address) return;

    setChecking(true);
    try {
      if (!(await ensureChain())) {
        throw new Error("Switch MetaMask to Unichain Sepolia to continue.");
      }
      const call = { ...params, account: address } as unknown as Parameters<typeof client.simulateContract>[0];
      try {
        await client.simulateContract(call);
      } catch (cause) {
        throw new WouldFailError(cause);
      }
      const gas = await client.estimateContractGas(call as unknown as Parameters<typeof client.estimateContractGas>[0]);
      // wagmi types writeContract per ABI; this hook is ABI-agnostic, so call it untyped.
      (write.writeContract as (p: unknown) => void)({ ...params, gas: (gas * 13n) / 10n });
    } catch (err) {
      console.error("[wallet]", err);
      setGuardError(err);
    } finally {
      setChecking(false);
    }
  };

  return {
    ...write,
    writeContract,
    isPending: checking || write.isPending,
    error: guardError ?? write.error,
  };
}
