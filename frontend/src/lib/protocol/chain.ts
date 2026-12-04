import { defineChain } from "viem";

/**
 * The app's one chain. Unichain Sepolia by default; a local Anvil fork can run under its own id
 * (NEXT_PUBLIC_CHAIN_ID=31337) so MetaMask keeps it apart from the real Unichain Sepolia.
 */
const CHAIN_ID = Number(process.env.NEXT_PUBLIC_CHAIN_ID ?? 1301);
const LOCAL = CHAIN_ID !== 1301;

export const unichainSepolia = defineChain({
  id: CHAIN_ID,
  name: LOCAL ? "Curythm local (Anvil)" : "Unichain Sepolia",
  nativeCurrency: {
    name: "Sepolia Ether",
    symbol: "ETH",
    decimals: 18,
  },
  rpcUrls: {
    default: {
      http: [
        process.env.NEXT_PUBLIC_UNICHAIN_SEPOLIA_RPC_URL ??
          "https://sepolia.unichain.org",
      ],
    },
  },
  blockExplorers: {
    default: {
      name: "Uniscan",
      url: "https://sepolia.uniscan.xyz",
    },
  },
  testnet: true,
});
