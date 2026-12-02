"use client";

import { useSwitchChain } from "wagmi";
import { unichainSepolia } from "@/lib/protocol/chain";

/**
 * Forces the wallet's active chain to Unichain Sepolia before a write call.
 * MetaMask's per-site active network can drift out of sync with wagmi's
 * cached `useChainId()` value, so writes call this first to avoid sending a
 * transaction to the wrong chain.
 */
export function useEnsureUnichainSepolia() {
  const { switchChainAsync } = useSwitchChain();

  return async () => {
    try {
      await switchChainAsync({ chainId: unichainSepolia.id });
      return true;
    } catch {
      return false;
    }
  };
}
