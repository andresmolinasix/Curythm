import { isAddress, type Address } from "viem";

/**
 * Where the curated screens read from. `fixture` (default) uses the numbers of
 * the real lifecycle run and simulates writes locally; `chain` reads the
 * deployed contracts below through wagmi. Inlined at build time.
 */
export type CuratedSource = "fixture" | "chain";

export const CURATED_SOURCE: CuratedSource = process.env.NEXT_PUBLIC_CURATED_SOURCE === "chain" ? "chain" : "fixture";

export const IS_FIXTURE = CURATED_SOURCE === "fixture";

const ZERO: Address = "0x0000000000000000000000000000000000000000";

function envAddress(value: string | undefined): Address {
  return value && isAddress(value) ? value : ZERO;
}

/**
 * Contract addresses for chain mode. Each must be set as a literal
 * `process.env.NEXT_PUBLIC_*` reference so Next.js inlines it.
 */
export const CURATED_ADDRESSES = {
  vault: envAddress(process.env.NEXT_PUBLIC_CURATED_VAULT),
  strategy: envAddress(process.env.NEXT_PUBLIC_CURATED_STRATEGY),
  hook: envAddress(process.env.NEXT_PUBLIC_CURATED_HOOK),
  oracle: envAddress(process.env.NEXT_PUBLIC_CURATED_ORACLE),
  usdc: envAddress(process.env.NEXT_PUBLIC_CURATED_USDC),
  stateView: envAddress(process.env.NEXT_PUBLIC_CURATED_STATE_VIEW),
  swapRouter: envAddress(process.env.NEXT_PUBLIC_CURATED_SWAP_ROUTER),
  riskEngine: envAddress(process.env.NEXT_PUBLIC_CURATED_RISK_ENGINE),
  hedgeReporter: envAddress(process.env.NEXT_PUBLIC_CURATED_HEDGE_REPORTER),
  trigger: envAddress(process.env.NEXT_PUBLIC_CURATED_TRIGGER),
  guardian: envAddress(process.env.NEXT_PUBLIC_CURATED_GUARDIAN),
} as const;

export type CuratedContract = keyof typeof CURATED_ADDRESSES;

/** True when chain mode is on and the address for `name` is configured. */
export function isConfigured(name: CuratedContract): boolean {
  return CURATED_SOURCE === "chain" && CURATED_ADDRESSES[name] !== ZERO;
}

export const ZERO_ADDRESS = ZERO;
