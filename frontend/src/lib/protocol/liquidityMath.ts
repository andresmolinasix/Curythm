const Q96 = 2n ** 96n;

/// sqrtPriceX96 at tick -60000 (TickMath.getSqrtPriceAtTick(-60000)).
export const SQRT_PRICE_AT_TICK_LOWER = 3945129629379410362911094632n;

/// sqrtPriceX96 at tick 60000 (TickMath.getSqrtPriceAtTick(60000)).
export const SQRT_PRICE_AT_TICK_UPPER = 1591101516320542774261326897414n;

function mulDiv(a: bigint, b: bigint, denominator: bigint): bigint {
  return (a * b) / denominator;
}

function getLiquidityForAmount0(sqrtPriceAX96: bigint, sqrtPriceBX96: bigint, amount0: bigint): bigint {
  const [lo, hi] = sqrtPriceAX96 < sqrtPriceBX96 ? [sqrtPriceAX96, sqrtPriceBX96] : [sqrtPriceBX96, sqrtPriceAX96];
  const intermediate = mulDiv(lo, hi, Q96);
  return mulDiv(amount0, intermediate, hi - lo);
}

function getLiquidityForAmount1(sqrtPriceAX96: bigint, sqrtPriceBX96: bigint, amount1: bigint): bigint {
  const [lo, hi] = sqrtPriceAX96 < sqrtPriceBX96 ? [sqrtPriceAX96, sqrtPriceBX96] : [sqrtPriceBX96, sqrtPriceAX96];
  return mulDiv(amount1, Q96, hi - lo);
}

/// BigInt port of LiquidityAmounts.getLiquidityForAmounts (Uniswap v4-core).
export function getLiquidityForAmounts(
  sqrtPriceX96: bigint,
  sqrtPriceAX96: bigint,
  sqrtPriceBX96: bigint,
  amount0: bigint,
  amount1: bigint,
): bigint {
  const [lo, hi] = sqrtPriceAX96 < sqrtPriceBX96 ? [sqrtPriceAX96, sqrtPriceBX96] : [sqrtPriceBX96, sqrtPriceAX96];

  if (sqrtPriceX96 <= lo) {
    return getLiquidityForAmount0(lo, hi, amount0);
  } else if (sqrtPriceX96 < hi) {
    const liquidity0 = getLiquidityForAmount0(sqrtPriceX96, hi, amount0);
    const liquidity1 = getLiquidityForAmount1(lo, sqrtPriceX96, amount1);
    return liquidity0 < liquidity1 ? liquidity0 : liquidity1;
  } else {
    return getLiquidityForAmount1(lo, hi, amount1);
  }
}
