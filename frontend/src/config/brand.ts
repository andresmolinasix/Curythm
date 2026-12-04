/**
 * Single place for the product name. Every page, the wallet metadata and the
 * storage keys read from here.
 */
export const BRAND = {
  name: "Curythm",
  /** Short label used in compact spots. */
  short: "C",
  /** One line describing the product, used in <meta> and the header. */
  description: "Provide ETH / USDC liquidity on Uniswap v4 and get paid back for impermanent loss.",
  /** Prefix for localStorage keys. Changing it forgets locally tracked positions. */
  storageKey: "curythm",
} as const;
