"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { Command, Gauge, Layers, Plus, Waves } from "lucide-react";
import { BRAND } from "@/config/brand";
import { BrandMark } from "@/components/brand-mark";
import { CommandPalette, openCommandPalette } from "@/components/command-palette";
import { Ticker } from "@/components/ticker";
import { cn } from "@/lib/utils";

export const NAV = [
  { href: "/app", label: "Overview", short: "Overview", icon: Gauge },
  { href: "/option", label: "Live option", short: "Option", icon: Waves },
  { href: "/open", label: "Open position", short: "Open", icon: Plus },
  { href: "/positions", label: "My positions", short: "Positions", icon: Layers },
] as const;

function isActive(pathname: string, href: string) {
  return href === "/app" ? pathname === "/app" : pathname.startsWith(href);
}

/**
 * Terminal-style frame: a navigation rail on the left, a live ticker across
 * the top, the page in the remaining canvas. On phones the rail becomes a
 * bottom tab bar.
 */
export function AppShell({ children }: { children: React.ReactNode }) {
  const pathname = usePathname();

  return (
    <div className="min-h-screen md:grid md:grid-cols-[4.25rem_minmax(0,1fr)] xl:grid-cols-[14rem_minmax(0,1fr)]">
      {/* Rail */}
      <aside className="sticky top-0 hidden h-screen flex-col border-r border-line bg-ink md:flex">
        <Link href="/app" className="flex h-14 items-center gap-2.5 border-b border-line px-4 xl:px-5" aria-label={`${BRAND.name} overview`}>
          <BrandMark animate className="size-7 shrink-0" />
          <span className="hidden text-[1.05rem] font-semibold tracking-[-0.02em] xl:inline">{BRAND.name}</span>
        </Link>

        <nav className="flex flex-1 flex-col gap-1 p-2.5 pt-4 xl:p-3 xl:pt-4" aria-label="Main">
          {NAV.map(({ href, label, icon: Icon }) => {
            const active = isActive(pathname, href);
            return (
              <Link
                key={href}
                href={href}
                aria-current={active ? "page" : undefined}
                title={label}
                className={cn(
                  "group flex h-10 items-center justify-center gap-3 rounded-xl px-2.5 text-sm transition-colors xl:justify-start",
                  active ? "bg-lavender font-medium text-graphite" : "text-muted hover:bg-raised hover:text-text",
                )}
              >
                <Icon className="size-[1.1rem] shrink-0" strokeWidth={active ? 2.2 : 1.8} />
                <span className="hidden xl:inline">{label}</span>
              </Link>
            );
          })}
        </nav>

        <div className="space-y-2 border-t border-line p-2.5 xl:p-3">
          <button
            type="button"
            onClick={openCommandPalette}
            className="flex h-10 w-full items-center justify-center gap-3 rounded-xl border border-line px-2.5 text-sm text-muted transition-colors hover:border-line-strong hover:text-text xl:justify-start"
            title="Command menu (⌘K)"
          >
            <Command className="size-4 shrink-0" />
            <span className="hidden flex-1 text-left xl:inline">Command</span>
            <kbd className="hidden rounded-md border border-line-strong px-1.5 tnum text-[0.62rem] text-faint xl:inline">⌘K</kbd>
          </button>
          <p className="hidden px-2.5 pb-1 tnum text-[0.62rem] leading-relaxed text-faint xl:block">
            Unichain Sepolia
            <br />
            Testnet · tokens have no value
          </p>
        </div>
      </aside>

      {/* Canvas */}
      <div className="flex min-w-0 flex-col pb-20 md:pb-0">
        <Ticker />
        <main className="mx-auto w-full max-w-[100rem] flex-1 px-4 py-6 sm:px-6 lg:px-8 lg:py-8">{children}</main>
      </div>

      {/* Phone tab bar */}
      <nav
        aria-label="Main"
        className="fixed inset-x-0 bottom-0 z-40 grid grid-cols-4 border-t border-line bg-ink/95 px-2 pb-[max(0.5rem,env(safe-area-inset-bottom))] pt-2 backdrop-blur md:hidden"
      >
        {NAV.map(({ href, short, icon: Icon }) => {
          const active = isActive(pathname, href);
          return (
            <Link
              key={href}
              href={href}
              aria-current={active ? "page" : undefined}
              className={cn(
                "flex flex-col items-center gap-1 rounded-xl py-1.5 text-[0.66rem]",
                active ? "bg-lavender text-graphite" : "text-muted",
              )}
            >
              <Icon className="size-[1.1rem]" />
              {short}
            </Link>
          );
        })}
      </nav>

      <CommandPalette />
    </div>
  );
}
