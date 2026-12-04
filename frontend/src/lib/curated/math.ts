import { encodeAbiParameters, formatUnits, keccak256, type Address, type Hex } from "viem";
import type { FeeQuote, LastMove } from "./types";

/** Vault (demo CuratedVault): 10 bps haircut against the caller on entry and exit. */
export const HAIRCUT_BPS = 10n;
export const BPS = 10_000n;
/** `_decimalsOffset() = 6`: shares have 6 + 6 = 12 decimals; virtual shares 10^6. */
export const SHARE_DECIMALS = 12;
const VIRTUAL_SHARES = 10n ** 6n;

/** Hook (ARCHITECTURE §5) and trigger (TimeWindowTrigger) parameters used by the demo run. */
export const BASE_FEE_PIPS = 3000;
export const SURCHARGE_MULTIPLIER_WAD = 2n * 10n ** 18n;
export const SURCHARGE_WINDOW_S = 12;
export const MOVE_THRESHOLD_BPS = 5n;
export const WAD = 10n ** 18n;

/** Hook config of the demo run (`demoHookConfig()`): fee clamp, oracle ages, pool-vs-oracle alert. */
export const MIN_FEE_PIPS = 2400;
export const MAX_FEE_PIPS = 6000;
export const ORACLE_ALERT_AGE_S = 330;
export const MAX_ORACLE_AGE_S = 360;
export const POOL_ORACLE_ALERT_BPS = 10;
/** StrategyManager NAV guard (`RangeConfig.maxPoolOracleDeviationBps`). */
export const NAV_GUARD_DEVIATION_BPS = 100;

/** PriceOracle defaults: quorum 2 of 3 signers, change bound 150 bps + 5 bps/s, updates at most 60 s old. */
export const ORACLE_QUORUM = 2;
export const ORACLE_SIGNERS = 3;
export const ORACLE_MAX_CHANGE_BPS = 150;
export const ORACLE_RECOVERY_BPS_PER_S = 5;
export const ORACLE_MAX_UPDATE_AGE_S = 60;

/** RiskEngine: hedge band 0.5 ETH per 10,000 USDC of LP capital. */
export const BAND_ETH_PER_10K_WAD = 5n * 10n ** 17n;

/** ALERT_* (CuratedTypes.sol). */
export const ALERT = {
  ORACLE_AGE: 1,
  ORACLE_STALE: 2,
  ORACLE_FAILED: 3,
  TRIGGER_FAILED: 4,
  RISK_FAILED: 5,
  POOL_ORACLE_DEVIATION: 6,
} as const;

/** SURCHARGE_MODE_* and SET_BY_* (CuratedTypes.sol). */
export const SURCHARGE_MODE = { NORMAL: 0, REDUCED: 1, OFF: 2 } as const;
export const SET_BY = { NONE: 0, MONITOR: 1, MULTISIG: 2 } as const;

/** FEE_REASON_* (CuratedTypes.sol). */
export const FEE_REASON = {
  BASE: 0,
  SURCHARGED: 1,
  ORACLE_FAILED: 2,
  ORACLE_STALE: 3,
  TRIGGER_FAILED: 4,
  SURCHARGE_PAUSED: 5,
} as const;

// --- Vault conversions (mirror demo CuratedVault._convertToShares / _convertToAssets) ----

/** Shares minted for `assets` USDC: priced at NAV × (1 + h), rounded down. */
export function previewDeposit(assets: bigint, totalAssets: bigint, totalSupply: bigint): bigint {
  return (assets * BPS * (totalSupply + VIRTUAL_SHARES)) / ((totalAssets + 1n) * (BPS + HAIRCUT_BPS));
}

/** USDC paid for `shares`: priced at NAV × (1 − h), rounded down. */
export function previewRedeem(shares: bigint, totalAssets: bigint, totalSupply: bigint): bigint {
  return (shares * (BPS - HAIRCUT_BPS) * (totalAssets + 1n)) / ((totalSupply + VIRTUAL_SHARES) * BPS);
}

/** Value of `shares` at NAV, with no haircut (what the shares are worth, not what they pay). */
export function valueAtNav(shares: bigint, totalAssets: bigint, totalSupply: bigint): bigint {
  return (shares * (totalAssets + 1n)) / (totalSupply + VIRTUAL_SHARES);
}

/** Largest share amount the idle buffer can pay now (mirrors demo `maxRedeem`). */
export function maxRedeemFor(balance: bigint, idleUsdc: bigint, totalAssets: bigint, totalSupply: bigint): bigint {
  const payable_ = (idleUsdc * BPS * (totalSupply + VIRTUAL_SHARES)) / ((totalAssets + 1n) * (BPS - HAIRCUT_BPS));
  return balance < payable_ ? balance : payable_;
}

/** Price of one whole share in USDC (number, for display). */
export function sharePrice(totalAssets: bigint, totalSupply: bigint): number {
  const oneShare = 10n ** BigInt(SHARE_DECIMALS);
  return Number(valueAtNav(oneShare, totalAssets, totalSupply)) / 1e6;
}

// --- Prices --------------------------------------------------------------------------------

/** Oracle price (USDC per ETH, 1e18) as a number. */
export function oraclePriceToNumber(price: bigint): number {
  return Number(formatUnits(price, 18));
}

/** Pool tick for a USDC-per-ETH price (token0 ETH 18 dec, token1 USDC 6 dec). */
export function priceToTick(price: number): number {
  return Math.floor(Math.log(price / 1e12) / Math.log(1.0001));
}

/** Signed difference between two prices, in bps of `reference`. */
export function deviationBps(price: number, reference: number): number {
  return ((price - reference) / reference) * 10_000;
}

/** keccak256(abi.encode(PoolKey)): the v4 PoolId. */
export function computePoolId(key: {
  currency0: Address;
  currency1: Address;
  fee: number;
  tickSpacing: number;
  hooks: Address;
}): Hex {
  return keccak256(
    encodeAbiParameters(
      [
        { type: "address" },
        { type: "address" },
        { type: "uint24" },
        { type: "int24" },
        { type: "address" },
      ],
      [key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks],
    ),
  );
}

// --- Fee quote (fixture mode) ------------------------------------------------------------

/**
 * The hook's quote as the TimeWindowTrigger prices it: inside the 12 s window
 * after a move larger than 5 bps, a swap in the move's direction pays ×2.
 * Up-move (+1) → buying ETH (zeroForOne = false) is surcharged; down-move (−1)
 * → selling ETH (zeroForOne = true).
 */
export function quoteFeeFixture(
  zeroForOne: boolean,
  lastMove: LastMove,
  nowSeconds: number,
  surchargePaused: boolean,
  oracleAgeSeconds = 0,
): FeeQuote {
  const base: FeeQuote = { feePips: BASE_FEE_PIPS, multiplierWad: WAD, reason: FEE_REASON.BASE };
  // beforeSwap order: oracle read → staleness → guardian pause → trigger.
  if (oracleAgeSeconds > MAX_ORACLE_AGE_S) return { ...base, reason: FEE_REASON.ORACLE_STALE };
  if (surchargePaused) return { ...base, reason: FEE_REASON.SURCHARGE_PAUSED };
  if (!surchargeWindowOpen(lastMove, nowSeconds)) return base;
  const withMove = (lastMove.direction > 0n && !zeroForOne) || (lastMove.direction < 0n && zeroForOne);
  if (!withMove) return base;
  return {
    feePips: Number((BigInt(BASE_FEE_PIPS) * SURCHARGE_MULTIPLIER_WAD) / WAD),
    multiplierWad: SURCHARGE_MULTIPLIER_WAD,
    reason: FEE_REASON.SURCHARGED,
  };
}

/** Seconds left in the surcharge window after the last move (0 when closed). */
export function surchargeSecondsLeft(lastMove: LastMove, nowSeconds: number): number {
  if (lastMove.direction === 0n || lastMove.sizeBps <= MOVE_THRESHOLD_BPS) return 0;
  const left = Number(lastMove.timestamp) + SURCHARGE_WINDOW_S - nowSeconds;
  return left > 0 ? Math.min(left, SURCHARGE_WINDOW_S) : 0;
}

export function surchargeWindowOpen(lastMove: LastMove, nowSeconds: number): boolean {
  return surchargeSecondsLeft(lastMove, nowSeconds) > 0;
}

// --- Formatting (complements @/lib/protocol/format) ------------------------------------------

function grouped(value: string, displayDecimals: number): string {
  const [whole, frac = ""] = value.split(".");
  const sign = whole.startsWith("-") ? "-" : "";
  const digits = BigInt(whole.replace("-", "")).toLocaleString("en-US");
  const f = frac.padEnd(displayDecimals, "0").slice(0, displayDecimals);
  return `${sign}${digits}${displayDecimals > 0 ? `.${f}` : ""}`;
}

/** Vault shares (12 decimals) as "9,990.009990". */
export function formatShares(raw: bigint, displayDecimals = 6): string {
  return grouped(formatUnits(raw, SHARE_DECIMALS), displayDecimals);
}

/** Signed USDC (1e6), e.g. hedge equity: "-$12.00" / "$500.00". */
export function formatSignedUsdc(raw: bigint, displayDecimals = 2): string {
  const abs = raw < 0n ? -raw : raw;
  return `${raw < 0n ? "-" : ""}$${grouped(formatUnits(abs, 6), displayDecimals)}`;
}

/** Fee in pips (1e6 = 100%) as a percentage: 3000 → "0.30%". */
export function formatPips(pips: number): string {
  return `${(pips / 10_000).toFixed(2)}%`;
}

/** Basis points as a percentage: 1500 → "15%". */
export function formatBpsPct(bps: bigint | number, digits = 0): string {
  return `${(Number(bps) / 100).toFixed(digits)}%`;
}

/** Large integer (liquidity) with grouping. */
export function formatInt(raw: bigint): string {
  return raw.toLocaleString("en-US");
}

/** Parse a decimal string into raw units; 0n on anything invalid. */
export function safeParseUnits(value: string, decimals: number): bigint {
  if (!value || !/^\d*\.?\d*$/.test(value)) return 0n;
  const [whole = "0", frac = ""] = value.split(".");
  const f = frac.slice(0, decimals).padEnd(decimals, "0");
  try {
    return BigInt(whole || "0") * 10n ** BigInt(decimals) + BigInt(f || "0");
  } catch {
    return 0n;
  }
}

/** Signed ETH (1e18) with a sign and fixed decimals: "+1.210" / "−0.067". */
export function formatSignedEth(raw: bigint, digits = 3): string {
  const n = Number(formatUnits(raw, 18));
  const sign = n > 0 ? "+" : n < 0 ? "−" : "";
  return `${sign}${Math.abs(n).toFixed(digits)}`;
}

/** WAD multiplier as "×2.0". */
export function formatMultiplier(wad: bigint, digits = 1): string {
  return `×${(Number((wad * 1000n) / WAD) / 1000).toFixed(digits)}`;
}

/** Seconds as "45 s", "5 min 30 s", "2 h 4 min". */
export function formatAge(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  if (s < 60) return `${s} s`;
  if (s < 3600) return `${Math.floor(s / 60)} min ${s % 60} s`;
  return `${Math.floor(s / 3600)} h ${Math.floor((s % 3600) / 60)} min`;
}

/** Fee reason in plain words (SwapClassified.reason). */
export function feeReasonText(reason: number): string {
  switch (reason) {
    case FEE_REASON.SURCHARGED:
      return "Traded in the direction of a fresh oracle move";
    case FEE_REASON.ORACLE_FAILED:
      return "Oracle unreadable: base fee (fail-open)";
    case FEE_REASON.ORACLE_STALE:
      return `Oracle older than ${MAX_ORACLE_AGE_S} s: base fee (fail-open)`;
    case FEE_REASON.TRIGGER_FAILED:
      return "Trigger unreadable: base fee (fail-open)";
    case FEE_REASON.SURCHARGE_PAUSED:
      return "Surcharge switched off by the guardian";
    default:
      return "No fresh move in its direction: base fee";
  }
}

/** ALERT_* code in plain words; `value` is the oracle age (codes 1, 2) or the deviation in bps (code 6). */
export function alertText(code: number, value: bigint): { title: string; text: string } {
  switch (code) {
    case ALERT.ORACLE_AGE:
      return { title: "Oracle getting old", text: `A swap saw an oracle price ${value.toString()} s old (alert at ${ORACLE_ALERT_AGE_S} s). Fees are still normal.` };
    case ALERT.ORACLE_STALE:
      return { title: "Oracle stale", text: `A swap saw an oracle price ${value.toString()} s old (limit ${MAX_ORACLE_AGE_S} s). The hook charged the base fee.` };
    case ALERT.ORACLE_FAILED:
      return { title: "Oracle unreadable", text: "The hook couldn't read the oracle and charged the base fee." };
    case ALERT.TRIGGER_FAILED:
      return { title: "Trigger unreadable", text: "The surcharge trigger failed and the hook charged the base fee." };
    case ALERT.RISK_FAILED:
      return { title: "Accounting skipped", text: "The RiskEngine call failed; this swap is missing from the counters. The swap itself went through." };
    case ALERT.POOL_ORACLE_DEVIATION:
      return { title: "Pool away from the oracle", text: `The pool price was ${value.toString()} bps from the oracle after a swap (alert above ${POOL_ORACLE_ALERT_BPS} bps).` };
    default:
      return { title: `Alert ${code}`, text: `Value ${value.toString()}` };
  }
}

// --- Concentrated-liquidity math (floats; fixture simulation only) ------------------------------

/** sqrt of the raw pool price (USDC 6 dec per ETH 18 dec) for a USDC-per-ETH price. */
export function sqrtRaw(price: number): number {
  return Math.sqrt(price / 1e12);
}

export function sqrtAtTick(tick: number): number {
  return Math.pow(1.0001, tick / 2);
}

/** Token amounts of a single range at `price`: ETH (number) and USDC (number). */
export function lpAmounts(liquidity: bigint, price: number, tickLower: number, tickUpper: number): { eth: number; usdc: number } {
  const L = Number(liquidity);
  const a = sqrtAtTick(tickLower);
  const b = sqrtAtTick(tickUpper);
  const s = Math.min(Math.max(sqrtRaw(price), a), b);
  return { eth: (L * (1 / s - 1 / b)) / 1e18, usdc: (L * (s - a)) / 1e6 };
}

/** Liquidity that a range at `price` holds for `valueUsdc` (both tokens valued at `price`). */
export function liquidityForValue(valueUsdc: number, price: number, tickLower: number, tickUpper: number): bigint {
  const unit = lpAmounts(10n ** 18n, price, tickLower, tickUpper);
  const perL = (unit.eth * price + unit.usdc) / 1e18;
  return perL > 0 ? BigInt(Math.floor(valueUsdc / perL)) : 0n;
}

/** sqrtPriceX96 for a USDC-per-ETH price (float precision: display and the fixture world only). */
export function priceToSqrtX96(price: number): bigint {
  return BigInt(Math.round(sqrtRaw(price) * 2 ** 48)) * 2n ** 48n;
}

/** Number → raw units (rounded down). */
export function toRaw(value: number, decimals: number): bigint {
  if (!Number.isFinite(value)) return 0n;
  const sign = value < 0 ? -1n : 1n;
  const [w, f = ""] = Math.abs(value).toFixed(decimals).split(".");
  return sign * (BigInt(w) * 10n ** BigInt(decimals) + BigInt((f || "0").padEnd(decimals, "0").slice(0, decimals)));
}

/** Hedge band (ETH 1e18) for an LP capital in USDC (1e6): band per 10k × capital / 10,000. */
export function bandFor(capitalUsdc: bigint): bigint {
  return (BAND_ETH_PER_10K_WAD * capitalUsdc) / 10_000_000_000n;
}

/** `targetRange()` of the demo policy: [floor(tick(P·(1 − below))), ceil(tick(P·(1 + above)))], aligned to spacing 60. */
export function targetRangeFor(price: number, widthBelowBps: bigint, widthAboveBps: bigint) {
  const below = 1 - Number(widthBelowBps) / 10_000;
  const above = 1 + Number(widthAboveBps) / 10_000;
  return {
    tickLower: Math.floor(priceToTick(price * below) / 60) * 60,
    tickUpper: Math.ceil(Math.ceil(Math.log((price * above) / 1e12) / Math.log(1.0001)) / 60) * 60,
  };
}
