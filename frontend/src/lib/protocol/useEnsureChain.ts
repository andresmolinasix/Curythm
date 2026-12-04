"use client";

import { useSwitchChain } from "wagmi";
import { unichainSepolia } from "@/lib/protocol/chain";
import { errorMessage } from "@/lib/utils";

type Eip1193 = { request: (args: { method: string; params?: unknown[] }) => Promise<unknown> };

/** Asks MetaMask to add the app's chain (MetaMask skips the prompt if it already knows it). */
async function addChain(): Promise<void> {
  const eth = (window as { ethereum?: Eip1193 }).ethereum;
  if (!eth) return;
  await eth.request({
    method: "wallet_addEthereumChain",
    params: [
      {
        chainId: `0x${unichainSepolia.id.toString(16)}`,
        chainName: unichainSepolia.name,
        nativeCurrency: unichainSepolia.nativeCurrency,
        rpcUrls: unichainSepolia.rpcUrls.default.http,
        blockExplorerUrls: [unichainSepolia.blockExplorers.default.url],
      },
    ],
  });
}

/**
 * Forces the wallet's active chain to the app's chain before a write call.
 * MetaMask's per-site active network can drift out of sync with wagmi's
 * cached `useChainId()` value, so writes call this first to avoid sending a
 * transaction to the wrong chain. If MetaMask doesn't know the chain (a local
 * Anvil fork on its own id), it is added first. Throws with MetaMask's reason
 * when the switch is refused.
 */
export function useEnsureUnichainSepolia() {
  const { switchChainAsync } = useSwitchChain();

  return async () => {
    try {
      await switchChainAsync({ chainId: unichainSepolia.id });
    } catch (first) {
      try {
        await addChain();
        await switchChainAsync({ chainId: unichainSepolia.id });
      } catch (second) {
        throw new Error(
          `Switch MetaMask to ${unichainSepolia.name} to continue. MetaMask said: ${errorMessage(second ?? first)}`,
        );
      }
    }
  };
}
