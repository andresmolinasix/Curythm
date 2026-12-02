/**
 * Single place for the product name. Every page, the wallet metadata and the
 * storage keys read from here.
 */
export const BRAND = {
  name: "Curythm",
  /** Short label used in compact spots (mobile header). */
  short: "C",
  /** One line describing the product, used in <meta> and the header. */
  description: "Open ETH / USDC liquidity positions with impermanent-loss coverage.",
  /** Prefix for localStorage keys. Changing it forgets locally tracked positions. */
  storageKey: "curythm",
} as const;
