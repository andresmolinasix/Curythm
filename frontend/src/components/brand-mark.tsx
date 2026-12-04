import { cn } from "@/lib/utils";

/**
 * The Curythm mark: a price waveform running through a coverage band.
 * The band is the range you're covered in; the line is the market's rhythm.
 */
export function BrandMark({ className, animate = false }: { className?: string; animate?: boolean }) {
  return (
    <svg viewBox="0 0 32 32" aria-hidden className={cn("size-8", className)}>
      <rect width="32" height="32" rx="9" className="fill-accent" />
      <rect x="4" y="11" width="24" height="10" rx="3" className="fill-white/20" />
      <path
        d="M4 16h4.5l2.2-5.5 3.6 11 3.4-13 3.2 11 1.9-3.5H28"
        fill="none"
        className={cn("stroke-white", animate && "draw-once")}
        style={animate ? ({ "--len": 70 } as React.CSSProperties) : undefined}
        strokeWidth="2.2"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}
