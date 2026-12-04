import type { Hex } from "viem";

/**
 * TypeScript shapes of the contract return values, as viem decodes them
 * (uint256/uint128/int256/int128 → bigint; int24/uint24/uint8 → number).
 * Fixtures and chain reads both produce exactly these shapes.
 */

/** CuratedTypes.NavBreakdown: all USDC (1e6), valued at the oracle price. */
export interface NavBreakdown {
  positionValue: bigint;
  idleUsdc: bigint;
  idleEthValue: bigint;
  hedgeEquity: bigint;
  marginInTransit: bigint;
  accruedCosts: bigint;
  total: bigint;
}

/** CuratedTypes.Position: the strategy's single active range. */
export interface Position {
  tickLower: number;
  tickUpper: number;
  liquidity: bigint;
  salt: Hex;
}

/** CuratedTypes.LastMove / OracleState. Price is USDC per ETH, 1e18. */
export interface LastMove {
  timestamp: bigint;
  direction: bigint;
  sizeBps: bigint;
}

export interface OracleState {
  price: bigint;
  sqrtPriceX96: bigint;
  timestamp: bigint;
  lastMove: LastMove;
}

/** `quoteFee(zeroForOne, amountSpecified)` → (feePips, multiplierWad, reason). */
export interface FeeQuote {
  feePips: number;
  multiplierWad: bigint;
  reason: number;
}

/** ICuratedHook.SwapClassified (amounts from the swapper's side: negative = paid in). */
export interface SwapClassified {
  zeroForOne: boolean;
  amount0: bigint;
  amount1: bigint;
  feePips: number;
  multiplierWad: bigint;
  flagged: boolean;
  oracleAge: bigint;
  reason: number;
}

/** One line in an activity list: a decoded event plus where it happened. */
export type CuratedEvent =
  | { kind: "Deposit"; assets: bigint; shares: bigint }
  | { kind: "Withdraw"; assets: bigint; shares: bigint }
  | { kind: "DepositReceived"; assets: bigint }
  | { kind: "IdleDeployed"; usdcIn: bigint; ethBought: bigint; liquidityAdded: bigint }
  | { kind: "OutOfRange"; tick: number; tickLower: number; tickUpper: number }
  | {
      kind: "Recentred";
      oldTickLower: number;
      oldTickUpper: number;
      newTickLower: number;
      newTickUpper: number;
      liquidity: bigint;
      method: number;
      swapAmountIn: bigint;
      swapAmountOut: bigint;
    }
  | ({ kind: "SwapClassified" } & SwapClassified)
  | RiskEvent;

export interface ActivityEntry {
  key: string;
  /** Block number (chain) or step number in the demo run (fixture). */
  block: bigint;
  /** Fixture mode: which step of the demo run, or "You" for a simulated action. */
  label?: string;
  hash?: Hex;
  event: CuratedEvent;
}

/** State of a read: loaded, still loading, or the NAV guard reverted the call. */
export type ReadStatus = "loading" | "ready" | "guard" | "error";

/** CuratedTypes.HedgeIntent (ETH 1e18; gap = deltaBook + hedgePosition). */
export interface HedgeIntent {
  deltaBook: bigint;
  hedgePosition: bigint;
  gap: bigint;
  band: bigint;
  timestamp: bigint;
}

/** CuratedTypes.HedgeReport (`IHedgeReporter.latest()`; USDC 1e6, ETH 1e18). */
export interface HedgeReport {
  position: bigint;
  equityUsdc: bigint;
  marginBalanceUsdc: bigint;
  fundingPaidUsdc: bigint;
  cumulativeDepositsUsdc: bigint;
  cumulativeWithdrawalsUsdc: bigint;
  timestamp: bigint;
  nonce: bigint;
}

/** CuratedTypes.RiskState (`IRiskEngine.riskState()`): cumulative counters. */
export interface RiskState {
  swapCount: bigint;
  flaggedSwapCount: bigint;
  flaggedVolumeUsdc: bigint;
  unflaggedVolumeUsdc: bigint;
  flaggedFeesUsdc: bigint;
  unflaggedFeesUsdc: bigint;
  oracleAlertCount: bigint;
  oracleStaleCount: bigint;
  failOpenCount: bigint;
  deltaBook: bigint;
  hedgePosition: bigint;
  lastUpdate: bigint;
}

/** CuratedTypes.HookConfig (`ICuratedHook.config()`). */
export interface HookConfig {
  baseFee: number;
  minFee: number;
  maxFee: number;
  maxMultiplierWad: bigint;
  oracleAlertAge: bigint;
  maxOracleAge: bigint;
  oracleGas: bigint;
  triggerGas: bigint;
  riskGas: bigint;
  maxPoolOracleDeviationBps: bigint;
}

/** CuratedTypes.GuardianState (`IGuardian.state()`). */
export interface GuardianState {
  surchargeMode: number;
  fallbackActive: boolean;
  depositsPaused: boolean;
  exitMode: boolean;
}

/** Events added for the fees, hedge, safety and operator screens. */
export type RiskEvent =
  | { kind: "Alert"; code: number; value: bigint }
  | { kind: "HedgeIntentRaised"; source: "hook" | "strategy"; intent: HedgeIntent }
  | ({ kind: "HedgeReported" } & HedgeReport)
  | { kind: "HedgePositionSet"; hedgePosition: bigint }
  | {
      kind: "PriceUpdated";
      price: bigint;
      lastMoveDirection: bigint;
      lastMoveSizeBps: bigint;
      signerCount: bigint;
    }
  | { kind: "UpdateHeld"; price: bigint; changeBps: bigint; allowedBps: bigint }
  | { kind: "SurchargePausedSet"; paused: boolean };
