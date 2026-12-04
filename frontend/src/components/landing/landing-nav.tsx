import Link from "next/link";
import { BRAND } from "@/config/brand";
import { BrandMark } from "@/components/brand-mark";

/** Sections of the landing page, in reading order. Each id is a section below the hero. */
export const LANDING_SECTIONS = [
  { id: "problem", label: "Problem" },
  { id: "solution", label: "Solution" },
  { id: "how-it-works", label: "How it works" },
  { id: "live", label: "Live" },
  { id: "architecture", label: "Architecture" },
] as const;

/** Top bar of the landing page: mark, section links, the way into the app. */
export function LandingNav() {
  return (
    <header className="sticky top-0 z-40 border-b border-line/60 bg-ink/70 backdrop-blur-md">
      <div className="mx-auto flex h-16 max-w-6xl items-center gap-8 px-5 sm:px-8">
        <Link href="/" className="flex items-center gap-2.5" aria-label={`${BRAND.name} home`}>
          <BrandMark className="size-7" />
          <span className="text-[1.05rem] font-semibold tracking-[-0.02em]">{BRAND.name}</span>
        </Link>

        <nav aria-label="Sections" className="hidden items-center gap-1 md:flex">
          {LANDING_SECTIONS.map((s) => (
            <a
              key={s.id}
              href={`#${s.id}`}
              className="rounded-xl px-3 py-2 text-sm text-muted transition-colors hover:bg-raised hover:text-text"
            >
              {s.label}
            </a>
          ))}
        </nav>

        <Link
          href="/vault"
          className="ml-auto inline-flex h-10 items-center rounded-xl bg-lavender px-5 text-sm font-medium text-graphite transition-colors hover:bg-lavender-soft"
        >
          Launch app
        </Link>
      </div>
    </header>
  );
}
