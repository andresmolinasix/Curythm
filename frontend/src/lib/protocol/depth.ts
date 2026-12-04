/**
 * Pool depth math.
 *
 * The pool's liquidity is piecewise constant between initialized ticks. We read
 * the initialized ticks from the tick bitmap, then walk outwards from the
 * current tick applying each tick's liquidityNet to get the liquidity of every
 * band. The band that holds the current price is the "active band": its
 * liquidity is the pool's active liquidity, and its value sizes the option.
 */

export const MIN_TICK = -887272;
export const MAX_TICK = 887272;

export interface InitializedTick {
  tick: number;
  liquidityNet: bigint;
}

export interface DepthBand {
  lower: number;
  upper: number;
  liquidity: bigint;
}

/**
 * Bands between `windowLower` and `windowUpper`, from the active liquidity at
 * `currentTick` and the initialized ticks inside the window (any order).
 */
export function buildBands(
  currentTick: number,
  activeLiquidity: bigint,
  ticks: InitializedTick[],
  windowLower: number,
  windowUpper: number,
): DepthBand[] {
  const sorted = [...ticks].sort((a, b) => a.tick - b.tick);
  const above = sorted.filter((t) => t.tick > currentTick);
  const atOrBelow = sorted.filter((t) => t.tick <= currentTick).reverse();

  const bands: DepthBand[] = [];

  // Walking down: crossing tick t leftwards removes its liquidityNet.
  let liquidity = activeLiquidity;
  let upper = above[0]?.tick ?? windowUpper;
  for (const t of atOrBelow) {
    bands.unshift({ lower: t.tick, upper, liquidity });
    liquidity -= t.liquidityNet;
    upper = t.tick;
  }
  if (upper > windowLower) bands.unshift({ lower: windowLower, upper, liquidity });

  // Walking up: crossing tick t rightwards adds its liquidityNet.
  liquidity = activeLiquidity;
  for (let i = 0; i < above.length; i++) {
    liquidity += above[i].liquidityNet;
    const next = above[i + 1]?.tick ?? windowUpper;
    if (next > above[i].tick) bands.push({ lower: above[i].tick, upper: next, liquidity });
  }

  return bands.map((b) => ({ ...b, liquidity: b.liquidity < 0n ? 0n : b.liquidity }));
}

export function bandAt(bands: DepthBand[], tick: number): DepthBand | undefined {
  return bands.find((b) => tick >= b.lower && tick < b.upper);
}

const Q96 = 2 ** 96;
/** ETH has 18 decimals, USDC 6. */
const ETH_UNIT = 1e18;
const USDC_UNIT = 1e6;

function sqrtAtTick(tick: number) {
  return Math.pow(1.0001, tick / 2);
}

/**
 * USDC value of `liquidity` spread over [lower, upper) at the given price:
 * the ETH side valued at the current price plus the USDC side.
 */
export function bandValueUsd(liquidity: bigint, sqrtPriceX96: bigint, lower: number, upper: number): number {
  if (liquidity === 0n) return 0;
  const L = Number(liquidity);
  const a = sqrtAtTick(lower);
  const b = sqrtAtTick(upper);
  const p = Math.min(Math.max(Number(sqrtPriceX96) / Q96, a), b);

  const amount0 = (L * (b - p)) / (p * b); // wei
  const amount1 = L * (p - a); // USDC raw units
  const priceUsdcPerEth = p * p * (ETH_UNIT / USDC_UNIT);

  return (amount0 / ETH_UNIT) * priceUsdcPerEth + amount1 / USDC_UNIT;
}

export function formatUsd(value: number, digits = 2): string {
  if (!Number.isFinite(value)) return "—";
  if (Math.abs(value) >= 1e12) return `$${value.toExponential(3)}`;
  return value.toLocaleString("en-US", { style: "currency", currency: "USD", minimumFractionDigits: digits, maximumFractionDigits: digits });
}
