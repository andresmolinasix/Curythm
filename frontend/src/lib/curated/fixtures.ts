import { parseEther, parseUnits, type Hex } from "viem";
import type { ActivityEntry, HedgeIntent, HedgeReport, NavBreakdown, OracleState, Position, RiskState } from "./types";

/**
 * Fixture data: the real lifecycle run (`test/e2e/Lifecycle.t.sol`, branch
 * demo/lifecycle), typed with the contract return shapes. The default state is
 * the one after the re-centre (step 7), before the 10% redemption (step 8), so
 * the redemption can be replayed on the Vault screen.
 *
 * Numbers marked "derived" were not printed by the run; they are computed
 * from the printed ones with the same formulas the contracts use.
 */

const usdc = (v: string) => parseUnits(v, 6);
const ZERO_SALT: Hex = `0x${"0".repeat(64)}`;

/** Oracle price after the move that pushed the pool out of range (USDC/ETH, 1e18). */
export const FIXTURE_ORACLE_PRICE = parseUnits("3381", 18);
/** sqrt(3381e-12) × 2^96: pool orientation (ETH 18 dec / USDC 6 dec). */
export const FIXTURE_SQRT_PRICE_X96 = 4606829817492976093364224n;
/** Pool tick after the re-centre repriced the pool to the oracle (floor of tick(3381)). */
export const FIXTURE_POOL_TICK = -195_061;

/** Range config of the demo (`demoRangeConfig()`). */
export const FIXTURE_RANGE_CONFIG = {
  widthBelowBps: 460n,
  widthAboveBps: 430n,
  edgeBufferBps: 50n,
  edgeDwell: 300n,
  method: 0,
  maxSlippageBps: 50n,
  maxPoolOracleDeviationBps: 100n,
} as const;

/** Active position after the re-centre: range −195,540 … −194,580. Liquidity derived from 8,623.86 USDC at 3,381. */
export const FIXTURE_POSITION: Position = {
  tickLower: -195_540,
  tickUpper: -194_580,
  liquidity: 3_127_237_415_655_839n,
  salt: ZERO_SALT,
};

/** First position (step 2): range −196,080 … −195,120 around 3,203.50 (tick −195,600). */
export const FIXTURE_FIRST_POSITION: Position = {
  tickLower: -196_080,
  tickUpper: -195_120,
  liquidity: 3_164_978_243_984_161n,
  salt: ZERO_SALT,
};

/** NAV after the re-centre: 10,128.14 = position 8,623.86 + buffer 1,504.27 + idle ETH 0. */
export const FIXTURE_NAV: NavBreakdown = {
  positionValue: 8_623_868_000n,
  idleUsdc: 1_504_275_000n,
  idleEthValue: 0n,
  hedgeEquity: 0n, // the demo NAV does not include hedge equity; see FIXTURE_HEDGE
  marginInTransit: 0n,
  accruedCosts: 0n,
  total: 10_128_143_000n,
};

/** Hedge venue report (MockHedgeReporter, step 6): shown next to NAV, not added to it. */
export const FIXTURE_HEDGE = {
  positionEth: -parseEther("1.21"),
  equityUsdc: usdc("500"),
};

/** LP fees earned in the run (RiskEngine counters): 12.00 surcharged + 16.98 base = 28.98. */
export const FIXTURE_FEES = {
  flaggedFeesUsdc: usdc("12"),
  unflaggedFeesUsdc: usdc("16.98"),
};

/** The demo oracle's last move before the swaps (step 3): +7 bps, 3,203.50 → 3,205.74. */
export const FIXTURE_MOVE = { direction: 1n, sizeBps: 7n } as const;

export const FIXTURE_ORACLE: OracleState = {
  price: FIXTURE_ORACLE_PRICE,
  sqrtPriceX96: FIXTURE_SQRT_PRICE_X96,
  timestamp: 0n, // fixture mode stamps the clock time
  lastMove: { timestamp: 0n, direction: FIXTURE_MOVE.direction, sizeBps: FIXTURE_MOVE.sizeBps },
};

/** The vault. One depositor: 10,000 USDC → 9,990.009990 shares (12 decimals). */
export const FIXTURE_VAULT = {
  totalSupply: 9_990_009_990_009_990n,
  depositCap: usdc("100000"),
  bufferTargetBps: 1500n,
  depositsPaused: false,
};

/** The connected (demo) wallet: the depositor of the run. */
export const FIXTURE_WALLET = {
  shares: 9_990_009_990_009_990n,
  usdc: usdc("2500"),
  eth: parseEther("2"),
  vaultAllowance: 0n,
  routerAllowance: 0n,
};

/** A wallet that has not deposited yet (empty state). */
export const FIXTURE_FRESH_WALLET = {
  shares: 0n,
  usdc: usdc("10000"),
  eth: parseEther("2"),
  vaultAllowance: 0n,
  routerAllowance: 0n,
};

/** Step 6: the hedge keeper shorts the step-5 gap; MockHedgeReporter records it (nonce 1) and forwards the position. */
export const FIXTURE_HEDGE_REPORT: HedgeReport = {
  position: -parseEther("1.21"),
  equityUsdc: usdc("500"),
  marginBalanceUsdc: usdc("500"),
  fundingPaidUsdc: 0n,
  cumulativeDepositsUsdc: usdc("500"),
  cumulativeWithdrawalsUsdc: 0n,
  timestamp: 0n, // fixture mode places it 105 s before the page opened (step 7 waited 100 s)
  nonce: 1n,
};

/** Step 5 (printed): book delta 1.210 ETH, band 0.425 ETH, no hedge yet → intent. */
export const FIXTURE_INTENT_STEP5: HedgeIntent = {
  deltaBook: parseEther("1.21"),
  hedgePosition: 0n,
  gap: parseEther("1.21"),
  band: parseEther("0.425"),
  timestamp: 0n,
};

/**
 * Step 7, the push out of range (derived): the range holds only USDC, so Δ_book = 0 and the gap is the full short
 * (−1.210 ETH). Band = 0.5 × 8,598.93 USDC (the range's value at its upper edge) / 10,000 = 0.429946 ETH.
 */
export const FIXTURE_INTENT_OUT_OF_RANGE: HedgeIntent = {
  deltaBook: 0n,
  hedgePosition: -parseEther("1.21"),
  gap: -parseEther("1.21"),
  band: parseEther("0.429946"),
  timestamp: 0n,
};

/**
 * Step 7, right after the re-centre (derived; the strategy emits it after every re-centre, ARCHITECTURE §7): the new
 * range holds 1.277169 ETH at 3,381 (= the ETH bought on the venue), the hedge is still −1.210, so the gap is
 * +0.067169 ETH. Band = 0.5 × 8,623.87 / 10,000 = 0.431193 ETH: inside the band, so the keeper leaves the hedge.
 */
export const FIXTURE_INTENT_RECENTRE: HedgeIntent = {
  deltaBook: parseEther("1.277169"),
  hedgePosition: -parseEther("1.21"),
  gap: parseEther("0.067169"),
  band: parseEther("0.431193"),
  timestamp: 0n,
};

/**
 * RiskEngine counters after step 7. Fees as printed (12.00 flagged; 4.80 + 0.10 + 12.08 = 16.98 normal). Volume is
 * the USDC side of each swap: 2,000 flagged; 1,595.20 + 32.07 + 4,027.94 = 5,655.21 normal (the last two derived).
 */
export const FIXTURE_RISK: Omit<RiskState, "deltaBook" | "hedgePosition" | "lastUpdate" | "flaggedFeesUsdc" | "unflaggedFeesUsdc"> = {
  swapCount: 4n,
  flaggedSwapCount: 1n,
  flaggedVolumeUsdc: usdc("2000"),
  unflaggedVolumeUsdc: usdc("5655.206096"),
  oracleAlertCount: 0n,
  oracleStaleCount: 0n,
  failOpenCount: 0n,
};

/** Δ_book and band after the re-centre (see FIXTURE_INTENT_RECENTRE). */
export const FIXTURE_DELTA_BOOK = FIXTURE_INTENT_RECENTRE.deltaBook;
export const FIXTURE_BAND = FIXTURE_INTENT_RECENTRE.band;

/** Hook, trigger and oracle parameters of the run. */
export const FIXTURE_HOOK_CONFIG = {
  baseFee: 3000,
  minFee: 2400,
  maxFee: 6000,
  maxMultiplierWad: 2n * 10n ** 18n,
  oracleAlertAge: 330n,
  maxOracleAge: 360n,
  maxPoolOracleDeviationBps: 10n,
} as const;
export const FIXTURE_TRIGGER = { window: 12n, moveBps: 5n, kWad: 2n * 10n ** 18n } as const;

/** Before step 1: oracle and pool at 3,203.50 (tick −195,600), empty vault. */
export const FIXTURE_GENESIS_PRICE = parseUnits("3203.5", 18);
export const FIXTURE_GENESIS_TICK = -195_600;

/** Events of the run, oldest first. `block` is the step number. */
export const FIXTURE_HISTORY: ActivityEntry[] = [
  {
    key: "s1-deposit",
    block: 1n,
    label: "Step 1",
    event: { kind: "Deposit", assets: usdc("10000"), shares: 9_990_009_990_009_990n },
  },
  { key: "s1-received", block: 1n, label: "Step 1", event: { kind: "DepositReceived", assets: usdc("10000") } },
  {
    key: "s2-deployed",
    block: 2n,
    label: "Step 2",
    // Buffer 1,502.12 kept; ETH bought derived from L at tick −195,600.
    event: {
      kind: "IdleDeployed",
      usdcIn: usdc("8497.88"),
      ethBought: parseEther("1.326005"),
      liquidityAdded: FIXTURE_FIRST_POSITION.liquidity,
    },
  },
  {
    key: "s3-price",
    block: 3n,
    label: "Step 3",
    // 2 of 3 signers; 3,203.50 → 3,205.74 (+7 bps).
    event: { kind: "PriceUpdated", price: parseUnits("3205.74", 18), lastMoveDirection: 1n, lastMoveSizeBps: 7n, signerCount: 2n },
  },
  {
    key: "s4-buy",
    block: 4n,
    label: "Step 4",
    // Buys ETH with 2,000 USDC right after the +7 bps up-move: ×2, 0.60%.
    event: {
      kind: "SwapClassified",
      zeroForOne: false,
      amount0: parseEther("0.620137"),
      amount1: -usdc("2000"),
      feePips: 6000,
      multiplierWad: 2n * 10n ** 18n,
      flagged: true,
      oracleAge: 0n,
      reason: 1,
    },
  },
  {
    key: "s4-sell",
    block: 4n,
    label: "Step 4",
    // Sells 0.5 ETH against the move: base 0.30%.
    event: {
      kind: "SwapClassified",
      zeroForOne: true,
      amount0: -parseEther("0.5"),
      amount1: usdc("1595.2"),
      feePips: 3000,
      multiplierWad: 10n ** 18n,
      flagged: false,
      oracleAge: 1n,
      reason: 0,
    },
  },
  { key: "s5-intent", block: 5n, label: "Step 5", event: { kind: "HedgeIntentRaised", source: "hook", intent: FIXTURE_INTENT_STEP5 } },
  {
    key: "s6-report",
    block: 6n,
    label: "Step 6",
    event: { kind: "HedgeReported", ...FIXTURE_HEDGE_REPORT },
  },
  { key: "s6-position", block: 6n, label: "Step 6", event: { kind: "HedgePositionSet", hedgePosition: FIXTURE_HEDGE_REPORT.position } },
  {
    key: "s6-sell",
    block: 6n,
    label: "Step 6",
    // Sells 0.01 ETH after the hedge: base fee, no new intent (gap 0.00997 ETH inside the band).
    // Derived: USDC out from L math at the step-5 pool price (3,216.83 → 3,215.68).
    event: {
      kind: "SwapClassified",
      zeroForOne: true,
      amount0: -parseEther("0.01"),
      amount1: usdc("32.066096"),
      feePips: 3000,
      multiplierWad: 10n ** 18n,
      flagged: false,
      oracleAge: 1n,
      reason: 0,
    },
  },
  {
    key: "s7-push",
    block: 7n,
    label: "Step 7",
    // The large buy that pushes the price out of range (base fee). Derived: fee = 28.98 − 12.00 − 4.80 − 0.10 (the
    // 0.01 ETH sell) = 12.08 → 4,027.94 USDC in; ETH out = the range's ETH at the step-6 price (L math), 1.219970.
    event: {
      kind: "SwapClassified",
      zeroForOne: false,
      amount0: parseEther("1.21997"),
      amount1: -usdc("4027.94"),
      feePips: 3000,
      multiplierWad: 10n ** 18n,
      flagged: false,
      oracleAge: 0n,
      reason: 0,
    },
  },
  { key: "s7-intent", block: 7n, label: "Step 7", event: { kind: "HedgeIntentRaised", source: "hook", intent: FIXTURE_INTENT_OUT_OF_RANGE } },
  {
    key: "s7-out",
    block: 7n,
    label: "Step 7",
    event: { kind: "OutOfRange", tick: -195_060, tickLower: -196_080, tickUpper: -195_120 },
  },
  {
    key: "s7-price",
    block: 7n,
    label: "Step 7",
    // 100 s later the bound allows 150 + 500 bps: the oracle follows the pool (+5.47%, recorded as a +500 bps move).
    event: { kind: "PriceUpdated", price: FIXTURE_ORACLE_PRICE, lastMoveDirection: 1n, lastMoveSizeBps: 500n, signerCount: 2n },
  },
  {
    key: "s7-recentred",
    block: 7n,
    label: "Step 7",
    // Method A: the removed capital (all USDC above the range) buys ETH on the mock venue at oracle − 5 bps (derived).
    event: {
      kind: "Recentred",
      oldTickLower: -196_080,
      oldTickUpper: -195_120,
      newTickLower: FIXTURE_POSITION.tickLower,
      newTickUpper: FIXTURE_POSITION.tickUpper,
      liquidity: FIXTURE_POSITION.liquidity,
      method: 0,
      swapAmountIn: usdc("4320.37"),
      swapAmountOut: parseEther("1.277169"),
    },
  },
  {
    key: "s7-intent-recentre",
    block: 7n,
    label: "Step 7",
    event: { kind: "HedgeIntentRaised", source: "strategy", intent: FIXTURE_INTENT_RECENTRE },
  },
];
