const USDC_DECIMALS = 6n;
const WAD_DECIMALS = 18n;
const ETH_DECIMALS = 18n;

function formatFixed(raw: bigint, tokenDecimals: bigint, displayDecimals: number): string {
  const divisor = 10n ** tokenDecimals;
  const whole = raw / divisor;
  const frac = raw % divisor;
  const fracStr = frac
    .toString()
    .padStart(Number(tokenDecimals), "0")
    .slice(0, displayDecimals);

  return `${whole.toLocaleString("en-US")}.${fracStr}`;
}

/// Render a USDC (6 decimal) amount as "$x.xx".
export function formatUsdc(raw: bigint, displayDecimals = 2): string {
  return `$${formatFixed(raw, USDC_DECIMALS, displayDecimals)}`;
}

/// Render a WAD (1e18) ratio as "x.xxx" with a trailing "x" multiplier suffix.
export function formatWad(raw: bigint, displayDecimals = 3): string {
  return `${formatFixed(raw, WAD_DECIMALS, displayDecimals)}x`;
}

/// Render a native ETH (1e18) amount as "x.xxxx".
export function formatEth(raw: bigint, displayDecimals = 4): string {
  return formatFixed(raw, ETH_DECIMALS, displayDecimals);
}

/// Render a "token1 (USDC) WAD" amount (PremiumMath/DivergenceMath, 1e18-scaled
/// dollar value — distinct from MockUSDC's 6-decimal raw units) as "$x.xx".
export function formatWadUsd(raw: bigint, displayDecimals = 6): string {
  return `$${formatFixed(raw, WAD_DECIMALS, displayDecimals)}`;
}

/// Render `quoteDivergence`'s (divergence, downside) pair as a signed WAD-USD amount.
export function formatDivergence(raw: bigint, downside: boolean, displayDecimals = 6): string {
  const sign = raw === 0n ? "" : downside ? "-" : "+";
  return `${sign}${formatWadUsd(raw, displayDecimals)}`;
}

/// Truncate an address as "0x1234...abcd".
export function formatAddress(address: string): string {
  return `${address.slice(0, 6)}...${address.slice(-4)}`;
}

const COVERAGE_STATE_LABELS = ["Active", "Partially Funded", "Lapsed", "Suspended"] as const;

/// Label for the coverage hook CoverageState (0=Active, 1=PartiallyFunded, 2=Lapsed, 3=Suspended).
export function coverageStateLabel(state: number): string {
  return COVERAGE_STATE_LABELS[state] ?? "Unknown";
}

const REGIME_LABELS = ["Bootstrap", "Mature"] as const;

/// Label for IReservePool.Regime (0=Bootstrap, 1=Mature).
export function regimeLabel(regime: number): string {
  return REGIME_LABELS[regime] ?? "Unknown";
}
