import Link from "next/link";
import { Check } from "lucide-react";
import { BRAND } from "@/config/brand";
import { HeroVisual } from "@/components/landing/hero-visual";

/** What the product does without: the four promises under the buttons. */
const PROMISES = ["No external perps", "No manual hedging", "No separate risk position", "Reserve-backed payouts"];

/**
 * First screen of the landing page. Draft copy: the final wording is the
 * team's own.
 */
export function Hero() {
  return (
    <section className="relative isolate overflow-hidden border-b border-line">
      <HeroVisual />

      <div className="relative mx-auto flex min-h-[calc(100svh-4rem)] max-w-6xl flex-col justify-center px-5 py-20 sm:px-8">
        <div className="flex max-w-2xl flex-col">
          <p className="rise inline-flex w-fit items-center gap-2.5 rounded-xl border border-line bg-panel/60 py-1 pl-3 pr-1 text-[0.75rem] text-muted backdrop-blur">
            <span className="live-dot size-1.5 rounded-full bg-active" />
            Live on Unichain Sepolia
            <span className="rounded-lg border border-line-strong bg-raised px-2 py-0.5 font-mono text-[0.62rem] uppercase tracking-[0.12em] text-text">
              Built on Uniswap v4
            </span>
          </p>

          <h1 className="rise mt-7 text-[clamp(2.75rem,5.6vw,5rem)] font-semibold leading-[1.02] tracking-[-0.032em] [animation-delay:60ms]">
            Keep the fees.
            <br />
            <span className="bg-gradient-to-r from-lavender via-lavender to-accent-ink bg-clip-text text-transparent">Cover the loss.</span>
          </h1>

          <p className="rise mt-7 max-w-xl text-[1.0625rem] leading-relaxed text-muted [animation-delay:120ms]">
            {BRAND.name} is a coverage layer built into Uniswap v4. Liquidity providers pay a small premium in USDC, and a shared reserve
            pays back part of their impermanent loss when they close the position.
          </p>

          <div className="rise mt-9 flex flex-wrap items-center gap-3 [animation-delay:180ms]">
            <Link
              href="/app"
              className="inline-flex h-12 items-center rounded-xl bg-lavender px-7 text-[0.9375rem] font-medium text-graphite transition-colors hover:bg-lavender-soft"
            >
              Launch app
            </Link>
            <a
              href="#how-it-works"
              className="inline-flex h-12 items-center rounded-xl border border-line-strong px-7 text-[0.9375rem] font-medium text-text transition-colors hover:bg-raised"
            >
              How it works
            </a>
          </div>

          <ul className="rise mt-10 flex flex-wrap gap-x-6 gap-y-2 [animation-delay:240ms]">
            {PROMISES.map((p) => (
              <li key={p} className="inline-flex items-center gap-1.5 font-mono text-[0.68rem] uppercase tracking-[0.12em] text-faint">
                <Check className="size-3.5 text-accent-ink" strokeWidth={2.5} />
                {p}
              </li>
            ))}
          </ul>
        </div>
      </div>
    </section>
  );
}
