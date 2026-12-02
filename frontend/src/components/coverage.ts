/** Coverage hook CoverageState: 0 Active, 1 PartiallyFunded, 2 Lapsed, 3 Suspended. */
export const COVERAGE = [
  { label: "Active", text: "text-active", dot: "bg-active", bar: "bg-active", ring: "border-active/40" },
  { label: "Partially funded", text: "text-partial", dot: "bg-partial", bar: "bg-partial", ring: "border-partial/40" },
  { label: "Lapsed", text: "text-lapsed", dot: "bg-lapsed", bar: "bg-lapsed", ring: "border-lapsed/40" },
  { label: "Suspended", text: "text-suspended", dot: "bg-suspended", bar: "bg-suspended", ring: "border-line-strong" },
] as const;

export function coverageStyle(state: number | undefined) {
  return COVERAGE[state ?? 3] ?? COVERAGE[3];
}
