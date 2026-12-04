import { createConfig, http } from "wagmi";
import { injected, mock } from "wagmi/connectors";
import { LOCAL_WALLET, unichainSepolia } from "@/lib/protocol/chain";

/** Id of the only connector: the MetaMask browser extension. */
export const METAMASK_EXTENSION_ID = "metaMask";

/**
 * MetaMask browser extension only (Chrome, Brave, Firefox, Edge), talking to
 * it through its standard EIP-1193 provider. No SDK, no QR flow.
 * Contract reads don't need a wallet: they go through the public RPC below.
 */
export const wagmiConfig = createConfig({
  chains: [unichainSepolia],
  connectors: [
    injected({ target: "metaMask", shimDisconnect: true }),
    // Local Anvil fork only: a test wallet whose transactions Anvil signs (impersonated account), no MetaMask.
    ...(LOCAL_WALLET ? [mock({ accounts: [LOCAL_WALLET], features: { reconnect: true } })] : []),
  ],
  // Don't list every wallet the browser announces; this app works with MetaMask.
  multiInjectedProviderDiscovery: false,
  transports: {
    [unichainSepolia.id]: http(),
  },
  ssr: true,
});

declare module "wagmi" {
  interface Register {
    config: typeof wagmiConfig;
  }
}
