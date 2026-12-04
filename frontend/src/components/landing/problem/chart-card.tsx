import { cn } from "@/lib/utils";

/**
 * Frame for one finding's chart: title, a badge saying whether the marks are
 * study figures or an illustrative shape, the plot, and an optional table view.
 */
export function ChartCard({
  title,
  source,
  children,
  table,
  className,
}: {
  title: string;
  /** "study": every mark is a published figure. "illustrative": qualitative shape only, no values. */
  source: "study" | "illustrative";
  children: React.ReactNode;
  table?: { head: readonly string[]; rows: readonly (readonly string[])[] };
  className?: string;
}) {
  return (
    <figure className={cn("surface rounded-2xl p-5 sm:p-6", className)}>
      <figcaption className="flex items-start justify-between gap-4">
        <span className="text-sm font-medium text-text">{title}</span>
        <span
          className={cn(
            "shrink-0 rounded-lg border px-2 py-0.5 font-mono text-[0.6rem] uppercase tracking-[0.12em]",
            source === "study" ? "border-accent/40 text-accent-ink" : "border-line-strong text-faint",
          )}
        >
          {source === "study" ? "Study figure" : "Illustrative shape"}
        </span>
      </figcaption>

      <div className="mt-5">{children}</div>

      {table ? (
        <details className="group mt-4 border-t border-line pt-3">
          <summary className="cursor-pointer list-none text-xs text-faint transition-colors hover:text-muted">
            <span className="group-open:hidden">Show as table</span>
            <span className="hidden group-open:inline">Hide table</span>
          </summary>
          <table className="tnum mt-3 w-full text-left text-xs">
            <thead>
              <tr className="text-faint">
                {table.head.map((h) => (
                  <th key={h} className="pb-1.5 font-normal">
                    {h}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {table.rows.map((row) => (
                <tr key={row.join("|")} className="border-t border-line text-muted">
                  {row.map((cell, i) => (
                    <td key={i} className="py-1.5">
                      {cell}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </details>
      ) : null}
    </figure>
  );
}

/** Legend entry: colour swatch plus a text label (identity is never colour alone). */
export function LegendItem({ swatch, label }: { swatch: string; label: string }) {
  return (
    <span className="inline-flex items-center gap-1.5 text-xs text-muted">
      <span className={cn("size-2.5 rounded-[3px]", swatch)} />
      {label}
    </span>
  );
}

/**
 * Number that GSAP counts up from 0 when it scrolls into view. The server
 * renders the final value, so it reads correctly without JS or with reduced motion.
 */
export function CountUp({
  value,
  decimals = 0,
  prefix = "",
  suffix = "",
  className,
}: {
  value: number;
  decimals?: number;
  prefix?: string;
  suffix?: string;
  className?: string;
}) {
  return (
    <span
      className={className}
      data-count={value}
      data-decimals={decimals}
      data-prefix={prefix}
      data-suffix={suffix}
    >
      {prefix}
      {value.toFixed(decimals)}
      {suffix}
    </span>
  );
}
