import { createConfig, http } from "wagmi";
import { injected, metaMask } from "wagmi/connectors";
import { BRAND } from "@/config/brand";
import { unichainSepolia } from "@/lib/protocol/chain";

export const wagmiConfig = createConfig({
  chains: [unichainSepolia],
  connectors: [
    injected({ shimDisconnect: true }),
    metaMask({ dappMetadata: { name: BRAND.name } }),
  ],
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
