import { FINDINGS, STUDY_INTRO, type FindingId } from "@/lib/landing/study";
import { CountUp } from "@/components/landing/problem/chart-card";
import {
  BasisCharts,
  EquilibriumChart,
  HedgeChart,
  InformedFlowCharts,
  LossChart,
  LvrChart,
  SendersChart,
  SurchargeCharts,
  VolatileDaysChart,
} from "@/components/landing/problem/charts";
import { ScrollMotion } from "@/components/landing/problem/scroll-motion";

const CHARTS: Record<FindingId, () => React.ReactNode> = {
  1: LossChart,
  2: LvrChart,
  3: VolatileDaysChart,
  4: InformedFlowCharts,
  5: EquilibriumChart,
  6: SendersChart,
  7: SurchargeCharts,
  8: HedgeChart,
  9: BasisCharts,
};

const GROUPS = [
  { key: "data", label: "What the data said" },
  { key: "strategy", label: "The strategy we modelled from it" },
] as const;

/**
 * The problem section of the landing page: the ETH / USDC study, its nine
 * findings and a chart for each, animated on scroll with GSAP.
 */
export function ProblemSection() {
  return (
    <section id="problem" data-stage="problem" data-stage-label="The problem" className="scroll-mt-16 border-b border-line">
      <ScrollMotion className="mx-auto max-w-6xl px-5 py-24 sm:px-8 sm:py-32">
        <header data-motion-block className="max-w-3xl">
          <p data-reveal className="eyebrow uppercase tracking-[0.14em] text-accent-ink">
            The problem
          </p>
          <h2 data-reveal className="mt-4 text-[clamp(2rem,4.2vw,3.25rem)] font-semibold leading-[1.05] tracking-[-0.03em]">
            Where LP losses actually come from
          </h2>
          <p data-reveal className="mt-6 text-[1.0625rem] leading-relaxed text-muted">
            {STUDY_INTRO.lead}
          </p>
          <p data-reveal className="mt-4 text-[1.0625rem] leading-relaxed text-text">
            {STUDY_INTRO.follow}
          </p>
        </header>

        <dl data-motion-block className="mt-14 grid grid-cols-2 gap-px overflow-hidden rounded-2xl border border-line bg-line lg:grid-cols-4">
          {STUDY_INTRO.stats.map((s) => (
            <div key={s.label} data-reveal className="bg-panel p-5 sm:p-6">
              <dt className="sr-only">{s.label}</dt>
              <dd>
                <p className="readout text-[clamp(2rem,3.6vw,2.75rem)] text-text">
                  <CountUp value={s.value} prefix={"prefix" in s ? s.prefix : ""} suffix={"suffix" in s ? s.suffix : ""} />
                </p>
                <p className="mt-2 text-xs leading-snug text-muted">{s.label}</p>
              </dd>
            </div>
          ))}
        </dl>

        {GROUPS.map((group) => (
          <div key={group.key} className="mt-24 sm:mt-32">
            <div data-motion-block className="flex items-center gap-4">
              <h3 data-reveal className="shrink-0 text-sm font-medium text-text">
                {group.label}
              </h3>
              <span data-reveal className="h-px flex-1 bg-line" />
            </div>

            <ol className="mt-12 grid gap-20 sm:gap-28">
              {FINDINGS.filter((f) => f.group === group.key).map((f) => {
                const Chart = CHARTS[f.id];
                return (
                  <li
                    key={f.id}
                    data-motion-block
                    data-stage={`finding-${f.id}`}
                    data-stage-label={`${String(f.id).padStart(2, "0")} · ${f.title}`}
                    className="scroll-mt-28 grid items-start gap-8 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)] lg:gap-14"
                  >
                    <div className="lg:sticky lg:top-28">
                      <p data-reveal className="readout text-[2.5rem] text-accent-ink">
                        {String(f.id).padStart(2, "0")}
                      </p>
                      <h4 data-reveal className="mt-4 text-[1.5rem] font-semibold leading-tight tracking-[-0.02em] text-text">
                        {f.title}
                      </h4>
                      <p data-reveal className="mt-4 text-[0.95rem] leading-relaxed text-muted">
                        {f.body}
                      </p>
                    </div>
                    <div data-reveal>
                      <Chart />
                    </div>
                  </li>
                );
              })}
            </ol>
          </div>
        ))}
      </ScrollMotion>
    </section>
  );
}
