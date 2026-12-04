/**
 * The hero's backdrop: the brand idea at full size, drawn like an instrument.
 *
 * A glass band (the covered range) floats over a floor grid. A price line with
 * market-like texture runs through it: lit inside the band, a faint hairline
 * where it breaks out, with the breakout annotated. It ends inside the band on
 * the price now, tagged the way a trading terminal tags the last price.
 * Purely decorative, hidden from assistive tech.
 */

const W = 700;
const H = 900;
const HORIZON = 600;
const VANISH_X = 420;
const STEPS = 280;
const BAND = { x: 40, y: 400, w: 580, h: 140 };
/** Vertical divisions inside the band, like time columns on a chart. */
const COLUMNS = 12;

/** Floor grid in perspective: rays from the vanishing point, rows closing in toward the horizon. */
function floorGrid() {
  const rays = Array.from({ length: 41 }, (_, i) => `M${VANISH_X} ${HORIZON} L${-2000 + i * 120} ${H}`);
  const rows = Array.from({ length: 14 }, (_, i) => {
    const y = HORIZON + (H - HORIZON) * Math.pow((i + 1) / 14, 2.2);
    return `M0 ${y.toFixed(1)} H${W}`;
  });
  return [...rays, ...rows].join(" ");
}

/**
 * The shape of the move (a slow swing, one sharp breakout above the band, back
 * inside) plus fine, uneven texture so it reads as a market, not a sine wave.
 */
function priceAt(i: number) {
  const t = i / STEPS;
  const shape =
    470 +
    30 * Math.sin(2 * Math.PI * 1.6 * t + 0.2) +
    10 * Math.sin(2 * Math.PI * 5.1 * t + 1.1) -
    95 * Math.exp(-(((t - 0.56) / 0.07) ** 2)) -
    10 * t;
  const texture = 3.2 * Math.sin(t * 211 + 0.7) + 2.1 * Math.sin(t * 367 + 2.3) + 1.4 * Math.sin(t * 613 + 4.1);
  return { x: BAND.x - 30 + t * (BAND.w + 30 - 64), y: shape + texture };
}

const POINTS = Array.from({ length: STEPS + 1 }, (_, i) => priceAt(i));
const LINE = POINTS.map((p, i) => `${i === 0 ? "M" : "L"}${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join(" ");
const AREA = `${LINE} L${POINTS[STEPS].x.toFixed(1)} ${BAND.y + BAND.h} L${POINTS[0].x.toFixed(1)} ${BAND.y + BAND.h} Z`;
const NOW = POINTS[STEPS];
const PEAK = POINTS.reduce((top, p) => (p.y < top.y ? p : top), POINTS[0]);

const mono = "fill-faint font-mono text-[9.5px] uppercase tracking-[0.16em]";

export function HeroVisual() {
  return (
    <div aria-hidden className="pointer-events-none absolute inset-0 overflow-hidden opacity-40 lg:left-[54%] lg:opacity-100">
      {/* One soft light behind the band */}
      <div className="absolute left-[2%] top-[38%] h-[22rem] w-[34rem] rounded-full bg-accent/20 blur-[120px]" />

      <svg viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="xMinYMid slice" className="absolute inset-0 size-full">
        <defs>
          <radialGradient id="hv-fade" cx="55%" cy="60%" r="60%">
            <stop offset="0%" stopColor="white" />
            <stop offset="100%" stopColor="white" stopOpacity="0" />
          </radialGradient>
          <mask id="hv-mask">
            <rect width={W} height={H} fill="url(#hv-fade)" />
          </mask>

          <clipPath id="hv-band">
            <rect x={BAND.x} y={BAND.y} width={BAND.w} height={BAND.h} rx="18" />
          </clipPath>

          <linearGradient id="hv-glass" x1="0" y1="0" x2="0.35" y2="1">
            <stop offset="0%" stopColor="var(--color-lavender)" stopOpacity="0.14" />
            <stop offset="60%" stopColor="var(--color-lavender)" stopOpacity="0.04" />
            <stop offset="100%" stopColor="var(--color-accent)" stopOpacity="0.1" />
          </linearGradient>
          <linearGradient id="hv-rim" x1="0" y1="0" x2="1" y2="0">
            <stop offset="0%" stopColor="white" stopOpacity="0" />
            <stop offset="25%" stopColor="white" stopOpacity="0.55" />
            <stop offset="100%" stopColor="white" stopOpacity="0.05" />
          </linearGradient>
          <linearGradient id="hv-area" x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stopColor="var(--color-lavender)" stopOpacity="0.2" />
            <stop offset="100%" stopColor="var(--color-lavender)" stopOpacity="0" />
          </linearGradient>
          <linearGradient id="hv-line" x1="0" y1="0" x2="1" y2="0">
            <stop offset="0%" stopColor="var(--color-accent-ink)" />
            <stop offset="55%" stopColor="var(--color-lavender)" />
            <stop offset="100%" stopColor="white" />
          </linearGradient>
          <filter id="hv-glow" x="-10%" y="-50%" width="120%" height="200%">
            <feGaussianBlur stdDeviation="4" />
          </filter>
        </defs>

        {/* Floor */}
        <g mask="url(#hv-mask)">
          <path d={floorGrid()} fill="none" stroke="var(--color-accent)" strokeOpacity="0.18" strokeWidth="0.8" />
          <line x1="0" x2={W} y1={HORIZON} y2={HORIZON} stroke="var(--color-lavender)" strokeOpacity="0.2" />
        </g>

        {/* Range edges, carried past the band as hairlines */}
        {[BAND.y, BAND.y + BAND.h].map((y) => (
          <line key={y} x1="0" x2={W} y1={y} y2={y} stroke="var(--color-lavender)" strokeOpacity="0.1" strokeDasharray="1 5" />
        ))}

        {/* Glass band with an instrument grid inside */}
        <rect x={BAND.x} y={BAND.y} width={BAND.w} height={BAND.h} rx="18" fill="url(#hv-glass)" />
        <g clipPath="url(#hv-band)">
          {Array.from({ length: COLUMNS - 1 }, (_, i) => {
            const x = BAND.x + ((i + 1) * BAND.w) / COLUMNS;
            return <line key={x} x1={x} x2={x} y1={BAND.y} y2={BAND.y + BAND.h} stroke="var(--color-lavender)" strokeOpacity="0.05" />;
          })}
          <line
            x1={BAND.x}
            x2={BAND.x + BAND.w}
            y1={BAND.y + BAND.h / 2}
            y2={BAND.y + BAND.h / 2}
            stroke="var(--color-lavender)"
            strokeOpacity="0.05"
          />
        </g>
        <rect
          x={BAND.x}
          y={BAND.y}
          width={BAND.w}
          height={BAND.h}
          rx="18"
          fill="none"
          stroke="var(--color-lavender)"
          strokeOpacity="0.22"
        />
        <line x1={BAND.x + 18} x2={BAND.x + BAND.w - 18} y1={BAND.y + 0.5} y2={BAND.y + 0.5} stroke="url(#hv-rim)" />

        {/* Ticks along the bottom edge */}
        {Array.from({ length: COLUMNS + 1 }, (_, i) => {
          const x = BAND.x + (i * BAND.w) / COLUMNS;
          return (
            <line
              key={x}
              x1={x}
              x2={x}
              y1={BAND.y + BAND.h + 6}
              y2={BAND.y + BAND.h + (i % 3 === 0 ? 14 : 10)}
              stroke="var(--color-lavender)"
              strokeOpacity="0.25"
            />
          );
        })}

        <text x={BAND.x} y={BAND.y - 12} className={mono}>
          Covered range
        </text>

        {/* Price outside the band: a quiet hairline */}
        <path d={LINE} fill="none" stroke="var(--color-lavender)" strokeOpacity="0.32" strokeWidth="1" strokeLinejoin="round" />

        {/* Price inside the band: lit */}
        <g clipPath="url(#hv-band)">
          <path d={AREA} fill="url(#hv-area)" />
          <path d={LINE} fill="none" stroke="var(--color-accent-ink)" strokeOpacity="0.55" strokeWidth="4" filter="url(#hv-glow)" />
          <path
            d={LINE}
            fill="none"
            stroke="url(#hv-line)"
            strokeWidth="1.75"
            strokeLinejoin="round"
            strokeLinecap="round"
            className="draw-once"
            style={{ "--len": 1600 } as React.CSSProperties}
          />
        </g>

        {/* Breakout annotation */}
        <line
          x1={PEAK.x}
          x2={PEAK.x}
          y1={PEAK.y - 6}
          y2={BAND.y - 58}
          stroke="var(--color-lavender)"
          strokeOpacity="0.3"
          strokeDasharray="2 3"
        />
        <circle cx={PEAK.x} cy={PEAK.y} r="3" fill="var(--color-ink)" stroke="var(--color-lavender)" strokeOpacity="0.7" />
        <text x={PEAK.x + 8} y={BAND.y - 52} className={mono}>
          Out of range
        </text>

        {/* The price now, tagged like a terminal's last price */}
        <line
          x1={NOW.x}
          x2={BAND.x + BAND.w}
          y1={NOW.y}
          y2={NOW.y}
          stroke="var(--color-lavender)"
          strokeOpacity="0.45"
          strokeDasharray="2 3"
        />
        <circle cx={NOW.x} cy={NOW.y} r="12" fill="var(--color-lavender)" fillOpacity="0.12" className="live-dot" />
        <circle cx={NOW.x} cy={NOW.y} r="4" fill="white" stroke="var(--color-accent)" strokeWidth="1.5" />
        <g transform={`translate(${BAND.x + BAND.w + 8} ${NOW.y - 10})`}>
          <rect width="58" height="20" rx="6" fill="var(--color-lavender)" />
          <text x="29" y="13.5" textAnchor="middle" className="fill-graphite text-[10.5px] font-semibold">
            In range
          </text>
        </g>
      </svg>

      {/* Fade into the page at the bottom and at the left edge */}
      <div className="absolute inset-x-0 bottom-0 h-40 bg-gradient-to-t from-ink to-transparent" />
      <div className="absolute inset-y-0 left-0 w-16 bg-gradient-to-r from-ink to-transparent" />
    </div>
  );
}
