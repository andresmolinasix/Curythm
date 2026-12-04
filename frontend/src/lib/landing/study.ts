/**
 * The ETH / USDC study behind the landing page's problem section.
 *
 * Only the published summary figures live here; nothing from the raw research
 * data. Charts whose shape needs a series we don't publish are drawn as
 * illustrative shapes and say so.
 */

export const STUDY_INTRO = {
  lead:
    "To answer our initial question, we’ve launched a data-driven study on ETH/USDC contrasting about two years of granular 1 second prices from a CEX against every swap in the 0.05% and 0.30% pools on Base and Unichain — about 126 million price ticks and 7 million swaps. to learn where LP losses actually come from, when they happen, and which interventions recover them.",
  follow: "What follows is what the data said, and the strategy we modelled from it.",
  stats: [
    { value: 2, prefix: "~", suffix: " yrs", label: "of 1-second CEX prices" },
    { value: 126, suffix: "M", label: "price ticks" },
    { value: 7, suffix: "M", label: "swaps" },
    { value: 4, label: "pools: 0.05% and 0.30% on Base and Unichain" },
  ],
} as const;

/** Published figures used by the charts. */
export const FIGURES = {
  /** Passive LP loss per $10k of in-range liquidity per day, both fee tiers. */
  lossPerDayUsd: { low: 9, high: 11 },
  /** The same loss, annualised, as a share of in-range liquidity. */
  lossPerYearPct: { low: 35, high: 40 },
  /** Realised LVR as a multiple of the theoretical bound σ²L√P/4. */
  lvrToBound: { tier005: 0.91, tier030: 0.5 },
  /** Fee-implied volatility, equal in both tiers. */
  feeImpliedVolPct: 45.5,
  /** Base fee and the break-even surcharge for arbitrage-like trades. */
  baseFeeBps: 5,
  breakEvenMultiplier: 1.32,
  breakEvenFeeBps: 6.6,
  /** Backtest sweep ranges. */
  sweep: { multiplier: [1.0, 2.0], volumeLossPct: [0, 50] },
  /** Binance USDT vs pool USDC basis, and the share of trade labels it flips. */
  basisBps: -7.6,
  labelsFlippedPct: 41,
} as const;

export type FindingId = 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9;

export type Finding = {
  id: FindingId;
  group: "data" | "strategy";
  title: string;
  body: string;
};

/** The nine findings, in the team's words. */
export const FINDINGS: readonly Finding[] = [
  {
    id: 1,
    group: "data",
    title: "Passive LPs lose in both fee tiers.",
    body: "In the 0.05% and the 0.30% pools alike: $9–$11 per $10k of in-range liquidity per day. Roughly 35–40% a year.",
  },
  {
    id: 2,
    group: "data",
    title: "The loss is adverse selection, and the theory predicts it.",
    body: "In the 0.05% pool realized LVR is 0.91× the theoretical bound (σ²L√P/4). The fee deters almost none of the arbitrage.",
  },
  {
    id: 3,
    group: "data",
    title: "Value destruction arrives on volatile days, within seconds.",
    body: "Losses concentrate on high-σ days and are taken mostly by trades executed within a second of a CEX move. Calm days are roughly break-even.",
  },
  {
    id: 4,
    group: "data",
    title: "The 0.30% tier deters arbitrage but not informed flow.",
    body: "Its LVR is about half the bound, yet it still loses: markouts keep worsening for minutes after the trade, the signature of informed traders rather than latency bots.",
  },
  {
    id: 5,
    group: "data",
    title: "Raising the static fee doesn’t help.",
    body: "LP capital moves between tiers until both earn the same per unit of liquidity — fee-implied vol is ≈45.5% in both pools. The static fee is an equilibrium, not a lever.",
  },
  {
    id: 6,
    group: "data",
    title: "The loss comes from stale prices, not from identifiable bad actors.",
    body: "Most of the markout loss is spread across many senders, including routed retail flow that happens to hit a stale quote. So the defence is pricing the mispricing (surcharge by signed pool-vs-reference gap), not blacklisting traders.",
  },
  {
    id: 7,
    group: "strategy",
    title: "The gap is closable with a modest surcharge.",
    body: "If arbitrage-like trades alone paid ~1.32× the base fee (6.6 bps instead of 5), the pool would break even at unchanged volume. Some volume will leave, so the real multiplier is higher; the backtest sweeps 1.0–2.0× against 0–50% volume loss.",
  },
  {
    id: 8,
    group: "strategy",
    title: "Hedging smooths, it doesn’t earn.",
    body: "A perp delta hedge leaves expected P&L unchanged and shrinks daily swings. It belongs to capital that must be market-neutral, not to the recovery plan. Options-based (gamma) hedging can’t be evaluated until an IV history exists.",
  },
  {
    id: 9,
    group: "strategy",
    title: "A measurement detail that matters for the product.",
    body: "Binance quotes ETH in USDT; the pool in USDC. The basis averaged −7.6 bps, more than the 5 bps fee — uncorrected, 41% of trade labels flip. The hook’s oracle has to be USDC-denominated.",
  },
];
