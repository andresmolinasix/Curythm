const Q96 = 2n ** 96n;

/** ETH has 18 decimals, USDC 6: human price = raw price * 10^(18-6). */
const DECIMAL_SHIFT = 1e12;

/** Human price of 1 ETH in USDC from a v4 sqrtPriceX96. */
export function sqrtPriceX96ToPrice(sqrtPriceX96: bigint): number {
  const ratio = Number(sqrtPriceX96) / Number(Q96);
  return ratio * ratio * DECIMAL_SHIFT;
}

/** Human price of 1 ETH in USDC at a tick. */
export function tickToPrice(tick: number): number {
  return Math.pow(1.0001, tick) * DECIMAL_SHIFT;
}

/**
 * USDC (raw, 6 decimals) needed alongside `amount0` wei of ETH so that both
 * sides are used fully at the current price. Returns null when the price is
 * outside the range (the position would then take a single asset).
 */
export function pairedAmount1(
  sqrtPriceX96: bigint,
  sqrtPriceAX96: bigint,
  sqrtPriceBX96: bigint,
  amount0: bigint,
): bigint | null {
  if (sqrtPriceX96 <= sqrtPriceAX96 || sqrtPriceX96 >= sqrtPriceBX96) return null;
  const liquidity = (amount0 * ((sqrtPriceX96 * sqrtPriceBX96) / Q96)) / (sqrtPriceBX96 - sqrtPriceX96);
  return (liquidity * (sqrtPriceX96 - sqrtPriceAX96)) / Q96;
}

const compactPrice = new Intl.NumberFormat("en-US", { notation: "compact", maximumFractionDigits: 2 });

export function formatPrice(value: number): string {
  if (!Number.isFinite(value)) return "—";
  if (value >= 1e15 || (value > 0 && value < 1e-4)) return value.toExponential(2);
  if (value >= 1e6) return compactPrice.format(value);
  return value.toLocaleString("en-US", { maximumFractionDigits: value >= 100 ? 2 : 6 });
}
