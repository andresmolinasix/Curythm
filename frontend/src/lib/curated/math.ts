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
): FeeQuote {
  const base: FeeQuote = { feePips: BASE_FEE_PIPS, multiplierWad: WAD, reason: FEE_REASON.BASE };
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
