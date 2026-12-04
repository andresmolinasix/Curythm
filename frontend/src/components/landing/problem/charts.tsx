import { FIGURES } from "@/lib/landing/study";
import { ChartCard, CountUp, LegendItem } from "@/components/landing/problem/chart-card";

/*
 * One chart per finding. Marks carry data attributes that ScrollMotion animates:
 *   data-grow-x="left|right"  bar grows along x from that side
 *   data-grow-y               bar grows up from its baseline
 *   data-draw                 solid line draws itself
 *   data-pop                  dot or cell scales in (staggered)
 *   data-shift-x="<px>"       marker slides in from that x offset
 *   data-fade                 fades in after the marks
 * Values come from FIGURES only; illustrative charts carry no numbers.
 */

const AXIS = "fill-faint text-[10px]";
const LABEL = "fill-muted text-[11px]";
const VALUE = "tnum fill-text text-[12px] font-medium";

/** Deterministic jitter so illustrative dots render the same on server and client. */
function seeded(seed: number) {
  let s = seed;
  return () => {
    s = (s * 1664525 + 1013904223) % 4294967296;
    return s / 4294967296;
  };
}

/* 1 ─ Passive LPs lose in both tiers ─────────────────────────────────────── */

export function LossChart() {
  const { lossPerDayUsd: day, lossPerYearPct: year } = FIGURES;
  const W = 480;
  const solidFrom = W * (1 - year.low / 100);
  const rangeFrom = W * (1 - year.high / 100);
  return (
    <ChartCard
      title="Passive LP loss, 0.05% and 0.30% pools"
      source="study"
      table={{
        head: ["Measure", "Both fee tiers"],
        rows: [
          ["Loss per $10k in range, per day", `$${day.low}–$${day.high}`],
          ["Loss per year, share of in-range liquidity", `${year.low}–${year.high}%`],
        ],
      }}
    >
      <div className="grid grid-cols-2 gap-6">
        <div>
          <p className="eyebrow">Per $10k in range, per day</p>
          <p className="readout mt-2 text-[clamp(2rem,4vw,2.75rem)] text-text">
            −$<CountUp value={day.low} />–<CountUp value={day.high} />
          </p>
        </div>
        <div>
          <p className="eyebrow">Per year</p>
          <p className="readout mt-2 text-[clamp(2rem,4vw,2.75rem)] text-text">
            −<CountUp value={year.low} />–<CountUp value={year.high} suffix="%" />
          </p>
        </div>
      </div>

      <svg viewBox="0 0 480 72" className="mt-6 w-full overflow-visible" role="img" aria-label={`Of $10,000 in range, ${year.low} to ${year.high} percent is lost over a year`}>
        <defs>
          <pattern id="loss-range-hatch" width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
            <rect width="6" height="6" className="fill-lapsed/25" />
            <line x1="0" y1="0" x2="0" y2="6" className="stroke-lapsed" strokeWidth="2" />
          </pattern>
        </defs>
        <rect x="0" y="8" width={W} height="26" rx="4" className="fill-raised" />
        <rect data-grow-x="right" x={rangeFrom} y="8" width={W - rangeFrom} height="26" rx="4" fill="url(#loss-range-hatch)">
          <title>{`${year.high}% upper end of the range`}</title>
        </rect>
        <rect data-grow-x="right" x={solidFrom} y="8" width={W - solidFrom} height="26" rx="4" className="fill-lapsed">
          <title>{`${year.low}% lower end of the range`}</title>
        </rect>
        <text x="0" y="56" className={LABEL}>
          $10,000 of in-range liquidity
        </text>
        <text x={W} y="56" textAnchor="end" className={LABEL}>
          {`${year.low}–${year.high}% lost over a year`}
        </text>
      </svg>

      <div className="mt-4 flex flex-wrap gap-2">
        {["0.05% pool", "0.30% pool"].map((t) => (
          <span key={t} className="rounded-lg border border-line-strong px-2 py-1 text-xs text-muted">
            {t} <span className="text-lapsed">· losing</span>
          </span>
        ))}
      </div>
    </ChartCard>
  );
}

/* 2 / 4 ─ Realised LVR against the theoretical bound ─────────────────────── */

const LVR_MAX = 1.1;
const lvrX = (v: number) => 8 + (v / LVR_MAX) * 464;

function LvrBars({ tiers }: { tiers: readonly ("tier005" | "tier030")[] }) {
  const rows = tiers.map((t, i) => ({
    key: t,
    label: t === "tier005" ? "0.05% pool" : "0.30% pool",
    value: FIGURES.lvrToBound[t],
    text: t === "tier005" ? `${FIGURES.lvrToBound.tier005}×` : `≈${FIGURES.lvrToBound.tier030}×`,
    fill: t === "tier005" ? "fill-series-a" : "fill-series-b",
    y: 40 + i * 52,
  }));
  const height = 40 + rows.length * 52 + 18;
  return (
    <svg viewBox={`0 0 480 ${height}`} className="w-full overflow-visible" role="img" aria-label="Realised LVR as a multiple of the theoretical bound">
      <line data-fade x1={lvrX(1)} x2={lvrX(1)} y1="18" y2={height - 22} className="stroke-text/50" strokeDasharray="3 4" />
      <text data-fade x={lvrX(1)} y="12" textAnchor="end" className={LABEL}>
        Theoretical bound σ²L√P/4
      </text>
      {rows.map((r) => (
        <g key={r.key}>
          <text x="8" y={r.y - 8} className={LABEL}>
            {r.label}
          </text>
          <text x={lvrX(r.value)} y={r.y - 8} textAnchor="end" className={VALUE}>
            {r.text}
          </text>
          <rect x="8" y={r.y} width={464 / LVR_MAX} height="22" rx="4" className="fill-raised" />
          <rect data-grow-x="left" x="8" y={r.y} width={lvrX(r.value) - 8} height="22" rx="4" className={r.fill}>
            <title>{`${r.label}: realised LVR ${r.text} the bound`}</title>
          </rect>
        </g>
      ))}
      {[0, 0.5, 1].map((t) => (
        <text key={t} x={lvrX(t)} y={height - 4} textAnchor={t === 0 ? "start" : "middle"} className={`tnum ${AXIS}`}>
          {`${t}×`}
        </text>
      ))}
    </svg>
  );
}

export function LvrChart() {
  return (
    <ChartCard
      title="Realised LVR vs. the theoretical bound, 0.05% pool"
      source="study"
      table={{ head: ["Pool", "Realised LVR / bound"], rows: [["0.05%", `${FIGURES.lvrToBound.tier005}×`]] }}
    >
      <LvrBars tiers={["tier005"]} />
      <p data-fade className="mt-4 text-xs text-muted">
        Realised LVR reaches <span className="tnum text-text">{Math.round(FIGURES.lvrToBound.tier005 * 100)}%</span> of the bound: the fee
        deters almost none of the arbitrage.
      </p>
    </ChartCard>
  );
}

/* 3 ─ Losses concentrate on volatile days ─────────────────────────────────── */

export function VolatileDaysChart() {
  const curve = (x: number) => 70 + 118 * Math.pow((x - 24) / 432, 2.6);
  const rand = seeded(7);
  const dots = Array.from({ length: 46 }, (_, i) => {
    const x = 28 + (i / 45) * 424 + (rand() - 0.5) * 10;
    const spread = 6 + ((x - 24) / 432) * 26;
    return { x, y: curve(x) + (rand() - 0.5) * spread };
  });
  return (
    <ChartCard title="LP P&L per day against that day's volatility" source="illustrative">
      <svg viewBox="0 0 480 226" className="w-full overflow-visible" role="img" aria-label="Illustrative: calm days sit near break-even, losses grow steeply on high-volatility days">
        <text x="24" y="12" className={LABEL}>
          LP P&L per day
        </text>
        <line x1="24" x2="456" y1="70" y2="70" className="stroke-line-strong" strokeDasharray="3 4" />
        <text x="20" y="74" textAnchor="end" className={AXIS}>
          0
        </text>
        <text data-fade x="30" y="50" className={LABEL}>
          Calm days ≈ break-even
        </text>
        <text data-fade x="456" y="40" textAnchor="end" className={LABEL}>
          High-σ days carry most of the loss
        </text>
        {dots.map((d, i) => (
          <circle key={i} data-pop cx={d.x} cy={d.y} r="3.5" className="fill-lapsed/50" />
        ))}
        <path data-draw d={`M24,${curve(24)} ${Array.from({ length: 24 }, (_, i) => {
          const x = 24 + ((i + 1) / 24) * 432;
          return `L${x.toFixed(1)},${curve(x).toFixed(1)}`;
        }).join(" ")}`} className="fill-none stroke-lapsed" strokeWidth="2" strokeLinecap="round" />
        <text x="24" y="220" className={AXIS}>
          Calm
        </text>
        <text x="240" y="220" textAnchor="middle" className={AXIS}>
          Daily volatility (σ) →
        </text>
        <text x="456" y="220" textAnchor="end" className={AXIS}>
          Volatile
        </text>
      </svg>
      <p data-fade className="mt-4 text-xs text-muted">
        The losing trades land <span className="text-text">within a second</span> of a CEX price move.
      </p>
    </ChartCard>
  );
}

/* 4 ─ 0.30% deters arbitrage, not informed flow ───────────────────────────── */

export function InformedFlowCharts() {
  const horizons = [
    { x: 40, label: "Trade" },
    { x: 92, label: "1 s" },
    { x: 176, label: "10 s" },
    { x: 270, label: "1 min" },
    { x: 392, label: "5 min" },
  ];
  return (
    <div className="grid gap-4">
      <ChartCard
        title="Realised LVR vs. the bound, both tiers"
        source="study"
        table={{
          head: ["Pool", "Realised LVR / bound"],
          rows: [
            ["0.05%", `${FIGURES.lvrToBound.tier005}×`],
            ["0.30%", `≈${FIGURES.lvrToBound.tier030}×`],
          ],
        }}
      >
        <LvrBars tiers={["tier005", "tier030"]} />
      </ChartCard>

      <ChartCard title="LP markout after the trade" source="illustrative">
        <div className="flex flex-wrap gap-4">
          <LegendItem swatch="bg-series-a" label="0.05% pool" />
          <LegendItem swatch="bg-series-b" label="0.30% pool" />
        </div>
        <svg viewBox="0 0 480 226" className="mt-3 w-full overflow-visible" role="img" aria-label="Illustrative: the 0.05% markout settles within a second, the 0.30% markout keeps worsening for minutes">
          <text x="40" y="14" className={LABEL}>
            LP markout (lower is worse)
          </text>
          <line x1="40" x2="452" y1="40" y2="40" className="stroke-line-strong" strokeDasharray="3 4" />
          <text x="34" y="44" textAnchor="end" className={AXIS}>
            0
          </text>
          <path data-draw d="M40,40 L92,124 L176,128 L270,130 L392,130" className="fill-none stroke-series-a" strokeWidth="2" strokeLinejoin="round" />
          <path data-draw d="M40,40 L92,66 L176,84 L270,98 L392,112" className="fill-none stroke-series-b" strokeWidth="2" strokeLinejoin="round" />
          <text data-fade x="400" y="134" className={LABEL}>
            0.05%
          </text>
          <text data-fade x="400" y="116" className={LABEL}>
            0.30%
          </text>
          {horizons.map((h) => (
            <text key={h.label} x={h.x} y="222" textAnchor="middle" className={AXIS}>
              {h.label}
            </text>
          ))}
        </svg>
        <dl data-fade className="mt-4 grid gap-2 text-xs sm:grid-cols-2">
          <div className="rounded-xl border border-line px-3 py-2">
            <dt className="text-text">0.05%: settled within ~1 s</dt>
            <dd className="text-muted">Latency bots</dd>
          </div>
          <div className="rounded-xl border border-line px-3 py-2">
            <dt className="text-text">0.30%: keeps worsening for minutes</dt>
            <dd className="text-muted">Informed flow</dd>
          </div>
        </dl>
      </ChartCard>
    </div>
  );
}

/* 5 ─ The static fee is an equilibrium ────────────────────────────────────── */

export function EquilibriumChart() {
  const vol = FIGURES.feeImpliedVolPct;
  const base = 176;
  const top = base - (vol / 60) * 140;
  const bars = [
    { x: 100, label: "0.05% pool", fill: "fill-series-a" },
    { x: 320, label: "0.30% pool", fill: "fill-series-b" },
  ];
  return (
    <ChartCard
      title="Fee-implied volatility by tier"
      source="study"
      table={{ head: ["Pool", "Fee-implied vol"], rows: bars.map((b) => [b.label.replace(" pool", ""), `≈${vol}%`]) }}
    >
      <svg viewBox="0 0 480 200" className="w-full overflow-visible" role="img" aria-label={`Fee-implied volatility is about ${vol} percent in both pools`}>
        <defs>
          <marker id="eq-arrow" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
            <path d="M0,0 L8,4 L0,8 z" className="fill-muted" />
          </marker>
        </defs>
        {bars.map((b) => (
          <g key={b.label}>
            <rect data-grow-y x={b.x} y={top} width="60" height={base - top} rx="4" className={b.fill}>
              <title>{`${b.label}: fee-implied vol ≈${vol}%`}</title>
            </rect>
            <text x={b.x + 30} y="194" textAnchor="middle" className={LABEL}>
              {b.label}
            </text>
          </g>
        ))}
        <line data-fade x1="60" x2="420" y1={top} y2={top} className="stroke-text/50" strokeDasharray="3 4" />
        <text data-fade x="240" y={top - 10} textAnchor="middle" className={VALUE}>
          {`≈${vol}% in both`}
        </text>
        <path data-fade d={`M168,${top + 34} C215,${top + 18} 265,${top + 18} 312,${top + 34}`} className="fill-none stroke-muted" strokeWidth="1.5" markerEnd="url(#eq-arrow)" />
        <path data-fade d={`M312,${top + 70} C265,${top + 86} 215,${top + 86} 168,${top + 70}`} className="fill-none stroke-muted" strokeWidth="1.5" markerEnd="url(#eq-arrow)" />
        <text data-fade x="240" y={top + 56} textAnchor="middle" className={LABEL}>
          LP capital moves
        </text>
      </svg>
    </ChartCard>
  );
}

/* 6 ─ Stale prices, not bad actors ────────────────────────────────────────── */

export function SendersChart() {
  const rand = seeded(23);
  const cols = 24;
  const rows = 7;
  const dots = Array.from({ length: cols * rows }, (_, i) => ({
    cx: 12 + (i % cols) * 19.6,
    cy: 12 + Math.floor(i / cols) * 19.6,
    r: 2.6 + rand() * 3.2,
    o: 0.35 + rand() * 0.6,
  }));
  return (
    <ChartCard title="Who takes the markout loss" source="illustrative">
      <svg viewBox="0 0 480 142" className="w-full" role="img" aria-label="Illustrative: the loss is spread across many senders with no dominant one">
        {dots.map((d, i) => (
          <circle key={i} data-pop cx={d.cx} cy={d.cy} r={d.r} className="fill-accent-ink" fillOpacity={d.o} />
        ))}
      </svg>
      <p className="mt-3 text-xs text-muted">Each dot is one sender. No single address dominates; routed retail flow is in there too.</p>
      <div data-fade className="mt-5 grid gap-3 sm:grid-cols-2">
        <div className="rounded-xl border border-line p-3">
          <p className="eyebrow">Doesn’t work</p>
          <p className="mt-1 text-sm text-muted line-through decoration-lapsed/70">Blacklisting traders</p>
        </div>
        <div className="rounded-xl border border-accent/40 bg-accent/10 p-3">
          <p className="eyebrow">The defence</p>
          <p className="mt-1 text-sm text-text">Price the mispricing: surcharge by signed pool-vs-reference gap</p>
        </div>
      </div>
    </ChartCard>
  );
}

/* 7 ─ A modest surcharge closes the gap ───────────────────────────────────── */

export function SurchargeCharts() {
  const { baseFeeBps, breakEvenFeeBps, breakEvenMultiplier, sweep } = FIGURES;
  const bx = (v: number) => (v / 8) * 472;
  const mx = (m: number) => 60 + ((m - sweep.multiplier[0]) / (sweep.multiplier[1] - sweep.multiplier[0])) * 400;
  const vy = (pct: number) => 180 - (pct / sweep.volumeLossPct[1]) * 160;
  const cells = Array.from({ length: 10 * 5 }, (_, i) => ({ x: 60 + (i % 10) * 40, y: 20 + Math.floor(i / 10) * 32 }));
  return (
    <div className="grid gap-4">
      <ChartCard
        title="Fee paid by arbitrage-like trades to break even"
        source="study"
        table={{
          head: ["Trade", "Fee"],
          rows: [
            ["Base fee", `${baseFeeBps} bps`],
            ["Arbitrage-like, break-even at unchanged volume", `${breakEvenFeeBps} bps (${breakEvenMultiplier}×)`],
          ],
        }}
      >
        <svg viewBox="0 0 480 140" className="w-full overflow-visible" role="img" aria-label={`Base fee ${baseFeeBps} bps; break-even surcharge ${breakEvenFeeBps} bps, ${breakEvenMultiplier} times`}>
          {[
            { y: 30, label: "Base fee", value: `${baseFeeBps} bps`, v: baseFeeBps, fill: "fill-line-strong" },
            { y: 86, label: "Arbitrage-like trades, break-even", value: `${breakEvenFeeBps} bps · ${breakEvenMultiplier}×`, v: breakEvenFeeBps, fill: "fill-accent" },
          ].map((r) => (
            <g key={r.label}>
              <text x="0" y={r.y - 8} className={LABEL}>
                {r.label}
              </text>
              <text x={bx(r.v)} y={r.y - 8} textAnchor="end" className={VALUE}>
                {r.value}
              </text>
              <rect data-grow-x="left" x="0" y={r.y} width={bx(r.v)} height="22" rx="4" className={r.fill} />
            </g>
          ))}
          {[0, 2, 4, 6, 8].map((t) => (
            <text key={t} x={bx(t)} y="134" textAnchor={t === 0 ? "start" : t === 8 ? "end" : "middle"} className={`tnum ${AXIS}`}>
              {`${t} bps`}
            </text>
          ))}
        </svg>
      </ChartCard>

      <ChartCard title="The backtest sweep" source="illustrative">
        <svg viewBox="0 0 480 226" className="w-full overflow-visible" role="img" aria-label="Backtest sweep from 1.0 to 2.0 times the base fee against 0 to 50 percent volume loss; break-even starts at 1.32 times with no volume lost and rises as volume leaves">
          <text x="0" y="10" className={LABEL}>
            Volume lost
          </text>
          {cells.map((c, i) => (
            <rect key={i} data-pop x={c.x + 1} y={c.y + 1} width="38" height="30" rx="3" className="fill-raised" />
          ))}
          <path data-draw d={`M${mx(breakEvenMultiplier)},${vy(0)} C${mx(1.5)},${vy(12)} ${mx(1.75)},${vy(30)} ${mx(1.98)},${vy(48)}`} className="fill-none stroke-accent-ink" strokeWidth="2" />
          <circle data-pop cx={mx(breakEvenMultiplier)} cy={vy(0)} r="6" className="fill-accent stroke-panel" strokeWidth="2" />
          <text data-fade x={mx(breakEvenMultiplier) - 12} y={vy(0) - 12} textAnchor="end" className={VALUE}>
            {`${breakEvenMultiplier}×, no volume lost`}
          </text>
          <text data-fade x={mx(1.98)} y={vy(48) - 8} textAnchor="end" className={LABEL}>
            break-even rises as volume leaves
          </text>
          {[0, 25, 50].map((p) => (
            <text key={p} x="52" y={vy(p) + 4} textAnchor="end" className={`tnum ${AXIS}`}>
              {`${p}%`}
            </text>
          ))}
          {[1, 1.5, 2].map((m) => (
            <text key={m} x={mx(m)} y="200" textAnchor="middle" className={`tnum ${AXIS}`}>
              {`${m.toFixed(1)}×`}
            </text>
          ))}
          <text x="260" y="220" textAnchor="middle" className={AXIS}>
            Surcharge multiplier on arbitrage-like trades
          </text>
        </svg>
      </ChartCard>
    </div>
  );
}

/* 8 ─ Hedging smooths, it doesn't earn ────────────────────────────────────── */

function bell(mean: number, sigma: number, peak: number, base: number) {
  const pts = Array.from({ length: 61 }, (_, i) => {
    const x = 20 + (i / 60) * 440;
    const y = base - peak * Math.exp(-((x - mean) ** 2) / (2 * sigma ** 2));
    return `${x.toFixed(1)},${y.toFixed(1)}`;
  });
  return `M20,${base} L${pts.join(" L")} L460,${base} Z`;
}

export function HedgeChart() {
  const base = 176;
  return (
    <ChartCard title="Distribution of daily LP P&L" source="illustrative">
      <div className="flex flex-wrap gap-4">
        <LegendItem swatch="bg-muted/60" label="Unhedged" />
        <LegendItem swatch="bg-accent" label="Perp delta hedge" />
      </div>
      <svg viewBox="0 0 480 206" className="mt-3 w-full overflow-visible" role="img" aria-label="Illustrative: the hedged distribution is narrower with the same mean">
        <path data-grow-y d={bell(240, 72, 66, base)} className="fill-muted/15 stroke-muted" strokeWidth="1.5" />
        <path data-grow-y d={bell(240, 30, 150, base)} className="fill-accent/20 stroke-accent-ink" strokeWidth="2" />
        <line x1="20" x2="460" y1={base} y2={base} className="stroke-line-strong" />
        <line data-fade x1="240" x2="240" y1="14" y2={base} className="stroke-text/50" strokeDasharray="3 4" />
        <text data-fade x="240" y="8" textAnchor="middle" className={LABEL}>
          Same expected P&L
        </text>
        <text data-fade x="272" y="54" className={LABEL}>
          Smaller daily swings
        </text>
        <text x="20" y="198" className={AXIS}>
          ← Losing days
        </text>
        <text x="460" y="198" textAnchor="end" className={AXIS}>
          Winning days →
        </text>
      </svg>
      <p data-fade className="mt-4 rounded-xl border border-line px-3 py-2 text-xs text-muted">
        Options-based (gamma) hedging: <span className="text-text">not evaluated yet</span>, it needs an IV history first.
      </p>
    </ChartCard>
  );
}

/* 9 ─ USDT vs USDC basis ──────────────────────────────────────────────────── */

export function BasisCharts() {
  const { basisBps, baseFeeBps, labelsFlippedPct } = FIGURES;
  const bx = (v: number) => 20 + ((v + 10) / 20) * 440;
  return (
    <div className="grid gap-4">
      <ChartCard
        title="Binance USDT quote vs. pool USDC, average basis"
        source="study"
        table={{
          head: ["Measure", "Value"],
          rows: [
            ["Average basis", `${basisBps} bps`],
            ["Pool fee", `${baseFeeBps} bps`],
          ],
        }}
      >
        <svg viewBox="0 0 480 116" className="w-full overflow-visible" role="img" aria-label={`The average basis of ${basisBps} bps sits outside the ${baseFeeBps} bps fee`}>
          <rect data-grow-x="left" x={bx(-baseFeeBps)} y="40" width={bx(baseFeeBps) - bx(-baseFeeBps)} height="24" rx="4" className="fill-accent/15 stroke-accent/50" />
          <text x="240" y="32" textAnchor="middle" className={LABEL}>
            {`Fee: ±${baseFeeBps} bps`}
          </text>
          <line x1="20" x2="460" y1="52" y2="52" className="stroke-line-strong" />
          <line x1={bx(0)} x2={bx(0)} y1="44" y2="60" className="stroke-muted" />
          <g data-shift-x={bx(0) - bx(basisBps)}>
            <line x1={bx(basisBps)} x2={bx(basisBps)} y1="34" y2="70" className="stroke-lapsed" strokeWidth="2" />
            <circle cx={bx(basisBps)} cy="52" r="6" className="fill-lapsed stroke-panel" strokeWidth="2" />
            <text x={bx(basisBps)} y="88" textAnchor="middle" className={VALUE}>
              {`Basis ${basisBps.toString().replace("-", "−")} bps`}
            </text>
          </g>
          {[-10, -5, 0, 5, 10].map((t) => (
            <text key={t} x={bx(t)} y="110" textAnchor="middle" className={`tnum ${AXIS}`}>
              {t.toString().replace("-", "−")}
            </text>
          ))}
        </svg>
      </ChartCard>

      <ChartCard
        title="Trade labels without the USDT → USDC correction"
        source="study"
        table={{ head: ["Labels", "Share"], rows: [["Flipped", `${labelsFlippedPct}%`], ["Unchanged", `${100 - labelsFlippedPct}%`]] }}
      >
        <div className="flex items-end gap-5">
          <p className="readout text-[clamp(2rem,4vw,2.75rem)] text-text">
            <CountUp value={labelsFlippedPct} suffix="%" />
          </p>
          <p className="pb-1 text-xs text-muted">of trade labels flip</p>
        </div>
        <div className="mt-4 grid grid-cols-20 gap-[3px]" role="img" aria-label={`${labelsFlippedPct} of 100 trade labels flip`}>
          {Array.from({ length: 100 }, (_, i) => (
            <span key={i} data-pop className={i < labelsFlippedPct ? "aspect-square rounded-[3px] bg-lapsed" : "aspect-square rounded-[3px] bg-raised"} />
          ))}
        </div>
        <div className="mt-3 flex flex-wrap gap-4">
          <LegendItem swatch="bg-lapsed" label="Flipped" />
          <LegendItem swatch="bg-raised" label="Unchanged" />
        </div>
        <p data-fade className="mt-4 text-xs text-muted">
          So the hook’s oracle has to be <span className="text-text">USDC-denominated</span>.
        </p>
      </ChartCard>
    </div>
  );
}
