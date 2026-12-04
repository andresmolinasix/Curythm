"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { ArrowLeftRight, Percent, Scale, ShieldCheck, SlidersHorizontal, Target, Vault } from "lucide-react";
import { BRAND } from "@/config/brand";
import { BrandMark } from "@/components/brand-mark";
import { CuratedTicker } from "@/components/curated/curated-ticker";
import { IS_FIXTURE } from "@/lib/curated/addresses";
import { cn } from "@/lib/utils";

export const CURATED_NAV = [
  { href: "/vault", label: "Vault", short: "Vault", icon: Vault },
  { href: "/strategy", label: "Strategy", short: "Strategy", icon: Target },
  { href: "/swap", label: "Swap", short: "Swap", icon: ArrowLeftRight },
  { href: "/fees", label: "Fees and toxic flow", short: "Fees", icon: Percent },
  { href: "/hedge", label: "Hedge", short: "Hedge", icon: Scale },
  { href: "/safety", label: "Oracle and safety", short: "Safety", icon: ShieldCheck },
  { href: "/operator", label: "Demo operator", short: "Operator", icon: SlidersHorizontal, demo: true },
] as const;

/**
 * The curated-liquidity frame: same rail, ticker and phone tab bar as the
 * reference AppShell (which has its own fixed navigation), with the curated
 * pages in the nav.
 */
export function CuratedShell({ children }: { children: React.ReactNode }) {
  const pathname = usePathname();

  return (
    <div className="min-h-screen md:grid md:grid-cols-[4.25rem_minmax(0,1fr)] xl:grid-cols-[14rem_minmax(0,1fr)]">
      {/* Rail */}
      <aside className="sticky top-0 hidden h-screen flex-col border-r border-line bg-ink md:flex">
        <Link href="/vault" className="flex h-14 items-center gap-2.5 border-b border-line px-4 xl:px-5" aria-label={`${BRAND.name} vault`}>
          <BrandMark animate className="size-7 shrink-0" />
          <span className="hidden text-[1.05rem] font-semibold tracking-[-0.02em] xl:inline">{BRAND.name}</span>
        </Link>

        <nav className="flex flex-1 flex-col gap-1 p-2.5 pt-4 xl:p-3 xl:pt-4" aria-label="Main">
          {CURATED_NAV.map((item) => {
            const { href, label, icon: Icon } = item;
            const active = pathname.startsWith(href);
            const demo = "demo" in item;
            return (
              <Link
                key={href}
                href={href}
                aria-current={active ? "page" : undefined}
                title={label}
                className={cn(
                  "group flex h-10 items-center justify-center gap-3 rounded-xl px-2.5 text-sm transition-colors xl:justify-start",
                  demo && "mt-3 border border-dashed border-partial/40",
                  active ? "bg-lavender font-medium text-graphite" : "text-muted hover:bg-raised hover:text-text",
                )}
              >
                <Icon className="size-[1.1rem] shrink-0" strokeWidth={active ? 2.2 : 1.8} />
                <span className="hidden xl:inline">{label}</span>
                {demo ? (
                  <span className={cn("ml-auto hidden rounded-md px-1.5 py-0.5 text-[0.6rem] font-medium xl:inline", active ? "bg-graphite/10 text-graphite" : "bg-partial/10 text-partial")}>
                    demo
                  </span>
                ) : null}
              </Link>
            );
          })}
        </nav>

        <div className="border-t border-line p-2.5 xl:p-3">
          <p className="hidden px-2.5 pb-1 tnum text-[0.62rem] leading-relaxed text-faint xl:block">
            {IS_FIXTURE ? (
              <>
                Demo data · lifecycle run
                <br />
                Writes are simulated locally
              </>
            ) : (
              <>
                Unichain Sepolia
                <br />
                Testnet · tokens have no value
              </>
            )}
          </p>
        </div>
      </aside>

      {/* Canvas */}
      <div className="flex min-w-0 flex-col pb-20 md:pb-0">
        <CuratedTicker />
        <main className="mx-auto w-full max-w-[100rem] flex-1 px-4 py-6 sm:px-6 lg:px-8 lg:py-8">{children}</main>
      </div>

      {/* Phone tab bar */}
      <nav
        aria-label="Main"
        className="fixed inset-x-0 bottom-0 z-40 grid grid-cols-7 border-t border-line bg-ink/95 px-2 pb-[max(0.5rem,env(safe-area-inset-bottom))] pt-2 backdrop-blur md:hidden"
      >
        {CURATED_NAV.map(({ href, short, icon: Icon }) => {
          const active = pathname.startsWith(href);
          return (
            <Link
              key={href}
              href={href}
              aria-current={active ? "page" : undefined}
              className={cn(
                "flex flex-col items-center gap-1 rounded-xl py-1.5 text-[0.58rem]",
                active ? "bg-lavender text-graphite" : "text-muted",
              )}
            >
              <Icon className="size-[1.1rem]" />
              {short}
            </Link>
          );
        })}
      </nav>
    </div>
  );
}
