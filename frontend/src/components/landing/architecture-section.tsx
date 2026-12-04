/**
 * The last landing section: the global architecture in one diagram. Same boxes and arrows as the pitch diagram
 * (claude.ai artifact "Curythm — Architecture"), drawn as one SVG that scales with the page and scrolls
 * sideways on a phone.
 */

type Kind = "hook" | "contract" | "outside" | "keeper";
type Card = { x: number; y: number; title: string; lines: string[]; kind: Kind };
type Arrow = { d: string; dashed?: boolean; accent?: boolean; head?: boolean; label: string };
type Label = { x: number; y: number; text: string; accent?: boolean; anchor?: "start" | "middle" };

const W = 240;
const H = 96;

const CARDS: Card[] = [
  { x: 64, y: 336, title: "Depositors", lines: ["USDC in, vault shares out"], kind: "outside" },
  { x: 384, y: 336, title: "CuratedVault", lines: ["ERC-4626 · NAV-priced shares", "cash buffer"], kind: "contract" },
  { x: 704, y: 336, title: "StrategyManager", lines: ["the only LP · one range", "NAV at oracle price"], kind: "contract" },
  { x: 1024, y: 336, title: "Swap venue", lines: ["external · rebalance swaps", "never in our pool"], kind: "outside" },
  { x: 1344, y: 336, title: "Guardian + Timelock", lines: ["pause · fallback · exit", "48 h timelocked changes"], kind: "contract" },
  { x: 64, y: 496, title: "Traders", lines: ["retail flow and arbitrage"], kind: "outside" },
  { x: 704, y: 496, title: "Uniswap v4 pool", lines: ["ETH / USDC · dynamic fee"], kind: "outside" },
  { x: 1024, y: 496, title: "CuratedHook", lines: ["0.30% base · 0.60% on toxic flow"], kind: "hook" },
  { x: 1344, y: 496, title: "RiskEngine", lines: ["book delta · hedge band", "fee stats"], kind: "contract" },
  { x: 1024, y: 656, title: "PriceOracle + Trigger", lines: ["2-of-3 signed · flags swaps", "chasing a move"], kind: "contract" },
  { x: 704, y: 816, title: "Range keeper", lines: ["deploys capital", "re-centres the range"], kind: "keeper" },
  { x: 1024, y: 816, title: "Oracle signers", lines: ["sign the ETH price", "every few seconds"], kind: "keeper" },
  { x: 1344, y: 816, title: "Hedge keeper", lines: ["shorts ETH perps", "reports on-chain"], kind: "keeper" },
];

const ARROWS: Arrow[] = [
  { d: "M304 384 H380", label: "Depositors to CuratedVault" },
  { d: "M624 384 H700", label: "CuratedVault to StrategyManager" },
  { d: "M944 384 H1020", label: "StrategyManager to the swap venue" },
  { d: "M304 544 H700", label: "Traders to the Uniswap v4 pool" },
  { d: "M944 544 H1020", accent: true, label: "Pool to CuratedHook on every swap" },
  { d: "M1264 544 H1340", label: "CuratedHook to RiskEngine" },
  { d: "M824 432 V492", label: "StrategyManager adds and removes liquidity" },
  { d: "M1144 656 V596", label: "Oracle and trigger feed the hook" },
  { d: "M1144 816 V756", dashed: true, label: "Signers push prices to the oracle" },
  { d: "M1464 592 V812", dashed: true, label: "RiskEngine raises hedge intents for the hedge keeper" },
  { d: "M704 864 H664 V416 H700", dashed: true, label: "Range keeper calls the StrategyManager" },
];

const LABELS: Label[] = [
  { x: 344, y: 370, text: "USDC", anchor: "middle" },
  { x: 504, y: 530, text: "swap", anchor: "middle" },
  { x: 984, y: 530, text: "each swap", anchor: "middle", accent: true },
  { x: 836, y: 466, text: "liquidity" },
  { x: 1156, y: 630, text: "price · last move" },
  { x: 1156, y: 790, text: "signed prices" },
  { x: 1476, y: 710, text: "hedge intent" },
  { x: 676, y: 702, text: "re-centre" },
];

const STYLE: Record<Kind, { fill: string; stroke: string; dash?: string; title: string; sub: string }> = {
  hook: { fill: "url(#arch-hook)", stroke: "none", title: "#16171a", sub: "#4b4763" },
  contract: { fill: "#131315", stroke: "#8840fc", title: "#f6f5fa", sub: "#a2a1ac" },
  outside: { fill: "#1b1c1f", stroke: "#34353a", title: "#f6f5fa", sub: "#a2a1ac" },
  keeper: { fill: "#0a0a0b", stroke: "#6c6b76", dash: "6 5", title: "#f6f5fa", sub: "#a2a1ac" },
};

const LEGEND: { label: string; className: string }[] = [
  { label: "the hook", className: "bg-gradient-to-br from-lavender-soft to-[#ccc2ff]" },
  { label: "Curythm contracts", className: "border border-accent" },
  { label: "users and outside venues", className: "border border-line-strong bg-raised" },
  { label: "off-chain keepers", className: "border border-dashed border-faint" },
];

export function ArchitectureSection() {
  return (
    <section id="architecture" data-stage="architecture" data-stage-label="Architecture" className="scroll-mt-16 border-b border-line">
      <div className="mx-auto max-w-6xl px-5 py-24 sm:px-8 sm:py-32">
        <header className="max-w-3xl">
          <p className="eyebrow uppercase tracking-[0.14em] text-accent-ink">Architecture</p>
          <h2 className="mt-4 text-[clamp(2rem,4.2vw,3.25rem)] font-semibold leading-[1.05] tracking-[-0.03em]">
            One pool, one hook, three keepers
          </h2>
          <p className="mt-6 text-[1.0625rem] leading-relaxed text-muted">
            Every swap passes through the hook, which prices it against a signed oracle: flow that chases a fresh move
            pays the surcharge, everything else pays the base fee. The vault&apos;s capital sits in a single range that
            the strategy keeps centred, and the risk engine tells the hedge keeper when the book&apos;s ETH exposure
            leaves its band.
          </p>
        </header>

        <div className="mt-14 overflow-x-auto rounded-2xl border border-line bg-panel">
          <svg
            viewBox="40 136 1568 816"
            role="img"
            aria-labelledby="arch-title"
            className="block w-full min-w-[880px]"
            style={{ fontFamily: "var(--font-instrument), system-ui, sans-serif" }}
          >
            <title id="arch-title">
              Curythm architecture: depositors fund the vault, the strategy provides the pool&apos;s only liquidity,
              every swap goes through the CuratedHook, which reads the signed oracle and reports to the RiskEngine;
              off-chain keepers re-centre the range, sign prices and hedge.
            </title>
            <defs>
              <linearGradient id="arch-hook" x1="0" y1="0" x2="0.4" y2="1">
                <stop offset="0" stopColor="#e8e3ff" />
                <stop offset="1" stopColor="#ccc2ff" />
              </linearGradient>
              <filter id="arch-glow" x="-30%" y="-60%" width="160%" height="220%">
                <feGaussianBlur stdDeviation="14" />
              </filter>
              <marker id="arch-head" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto">
                <path d="M0 0 L8 4 L0 8 Z" fill="#a2a1ac" />
              </marker>
              <marker id="arch-head-accent" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto">
                <path d="M0 0 L8 4 L0 8 Z" fill="#8840fc" />
              </marker>
            </defs>

            <rect x="48" y="144" width="1552" height="496" rx="20" fill="#0f0f11" stroke="#252629" />
            <rect x="48" y="784" width="1552" height="160" rx="20" fill="none" stroke="#34353a" strokeDasharray="6 6" />
            <text x="72" y="172" fontSize="12" fontWeight="500" letterSpacing="0.6" fill="#a2a1ac">
              ON-CHAIN · UNICHAIN
            </text>
            <text x="72" y="812" fontSize="12" fontWeight="500" letterSpacing="0.6" fill="#a2a1ac">
              OFF-CHAIN KEEPERS
            </text>

            {ARROWS.map((a) => (
              <path
                key={a.d}
                d={a.d}
                fill="none"
                stroke={a.accent ? "#8840fc" : "#a2a1ac"}
                strokeWidth="2"
                strokeLinecap="round"
                strokeLinejoin="round"
                strokeDasharray={a.dashed ? "6 6" : undefined}
                markerEnd={a.accent ? "url(#arch-head-accent)" : "url(#arch-head)"}
                aria-label={a.label}
              />
            ))}

            {CARDS.map((c) => {
              const s = STYLE[c.kind];
              const cx = c.x + W / 2;
              const top = c.y + H / 2 - (c.lines.length * 17 + 20) / 2 + 15;
              return (
                <g key={c.title}>
                  {c.kind === "hook" ? (
                    <rect x={c.x} y={c.y} width={W} height={H} rx="14" fill="#8840fc" opacity="0.45" filter="url(#arch-glow)" />
                  ) : null}
                  <rect
                    x={c.x + 0.5}
                    y={c.y + 0.5}
                    width={W - 1}
                    height={H - 1}
                    rx="14"
                    fill={s.fill}
                    stroke={s.stroke}
                    strokeDasharray={s.dash}
                  />
                  <text x={cx} y={top} textAnchor="middle" fontSize="15" fontWeight="600" fill={s.title}>
                    {c.title}
                  </text>
                  {c.lines.map((l, i) => (
                    <text key={l} x={cx} y={top + 20 + i * 17} textAnchor="middle" fontSize="13" fill={s.sub}>
                      {l}
                    </text>
                  ))}
                </g>
              );
            })}

            {LABELS.map((l) => (
              <text
                key={l.text}
                x={l.x}
                y={l.y}
                textAnchor={l.anchor ?? "start"}
                fontSize="13"
                fill={l.accent ? "#b08bff" : "#a2a1ac"}
              >
                {l.text}
              </text>
            ))}
          </svg>
        </div>

        <ul className="mt-6 flex flex-wrap gap-x-7 gap-y-3 text-[0.8125rem] text-muted">
          {LEGEND.map((l) => (
            <li key={l.label} className="inline-flex items-center gap-2">
              <span aria-hidden className={`inline-block size-3.5 rounded ${l.className}`} />
              {l.label}
            </li>
          ))}
        </ul>
      </div>
    </section>
  );
}
