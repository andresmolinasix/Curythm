"use client";

import { ArrowDownRight, ArrowUpRight, Lock } from "lucide-react";
import { DepthBars } from "@/components/depth-bars";
import { Button, PageHeader, Panel, Row } from "@/components/ui";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatUsd } from "@/lib/protocol/depth";
import { formatPrice, tickToPrice } from "@/lib/protocol/poolMath";
import { useMarketDepth, useOptionResizes, type Resize } from "@/lib/protocol/useLiveOption";
import { cn } from "@/lib/utils";

const explorer = unichainSepolia.blockExplorers.default.url;

export default function LiveOptionPage() {
  const depth = useMarketDepth();
  const { resizes, status } = useOptionResizes(depth.data?.bands);
  const d = depth.data;
  const band = d?.activeBand;
  const last = resizes[0];

  // Frame the band with some room on each side, inside the area we read.
  const bandSpan = band ? band.upper - band.lower : 0;
  const min = band && d ? Math.max(d.windowLower, band.lower - bandSpan * 0.08) : 0;
  const max = band && d ? Math.min(d.windowUpper, band.upper + bandSpan * 0.08) : 1;

  return (
    <div className="space-y-4">
      <PageHeader
        title="Live option"
        description="An option sized to the liquidity working at today's price. Every trade moves the price through that liquidity, and the option resizes to match what's there."
      />

      <section className="on-light rise rounded-2xl p-5 [animation-delay:80ms]">
        <div className="flex flex-wrap items-end justify-between gap-x-8 gap-y-3">
          <div>
            <p className="eyebrow">Option size now</p>
            <p className="readout mt-1.5 text-[1.75rem] text-text">
              {d ? formatUsd(d.optionValue) : <span className="text-faint">…</span>}
            </p>
            <p className="tnum mt-1.5 h-4 text-xs">
              {last?.delta !== undefined ? <Delta value={last.delta} suffix=" on the last trade" /> : <span className="text-faint">Waiting for the next trade</span>}
            </p>
          </div>
          <dl className="tnum flex flex-wrap gap-x-6 gap-y-3 text-[0.8125rem]">
            <div>
              <dt className="eyebrow">Pool price</dt>
              <dd className="mt-1">{d ? formatPrice(d.price) : "…"}</dd>
            </div>
            <div>
              <dt className="eyebrow">Sized from</dt>
              <dd className="mt-1">
                {band ? `${formatPrice(tickToPrice(band.lower))} – ${formatPrice(tickToPrice(band.upper))}` : "…"}
              </dd>
            </div>
            <div>
              <dt className="eyebrow">Last resize</dt>
              <dd className="mt-1">{last ? `block ${last.block.toString()}` : "—"}</dd>
            </div>
          </dl>
        </div>

        <div
          className="mt-5"
          role="img"
          aria-label={band ? `Depth around the price. The option is sized from the band ${formatPrice(tickToPrice(band.lower))} to ${formatPrice(tickToPrice(band.upper))}.` : "Loading depth"}
        >
          <DepthBars
            min={min}
            max={max}
            bands={d?.bands}
            zone={{ lower: band?.lower ?? min, upper: band?.upper ?? min }}
            tick={d?.tick}
            beatKey={depth.dataUpdatedAt}
          />
        </div>

        <p className="mt-2 flex items-center gap-1.5 text-[0.6875rem] text-faint">
          <span className="size-2 shrink-0 rounded-[2px] bg-accent/45" />
          Band sizing the option. When a trade carries the price into the next band, its depth becomes the new size.
        </p>
      </section>

      {depth.isError ? (
        <p className="text-sm text-lapsed">Can&apos;t read the pool right now. Check your connection; it retries every few seconds.</p>
      ) : null}

      <div className="grid gap-4 lg:grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)]">
        <Panel
          className="self-start"
          title="Resizes"
          aside={
            <span className="inline-flex items-center gap-1.5 text-xs text-muted">
              <span className={cn("size-1.5 rounded-full", status === "live" ? "live-dot bg-active" : status === "error" ? "bg-lapsed" : "bg-faint")} />
              {status === "live" ? "Live" : status === "error" ? "Can't reach the network" : "Loading"}
            </span>
          }
        >
          {resizes.length === 0 ? (
            <p className="text-sm text-muted">
              {status === "loading"
                ? "Loading recent trades…"
                : "No trades on ETH / USDC in the last few hours. The next one resizes the option and shows up here."}
            </p>
          ) : (
            <ol className="max-h-[28rem] overflow-y-auto pr-1">
              {resizes.map((r) => (
                <ResizeRow key={r.key} resize={r} />
              ))}
            </ol>
          )}
        </Panel>

        <Panel title="Open this option" className="self-start">
          <dl className="divide-y divide-line">
            <Row label="Size if opened now" value={d ? formatUsd(d.optionValue) : "…"} />
            <Row label="Pair" value="ETH / USDC" />
            <Row label="Resizes" value="After every trade" />
          </dl>
          <Button variant="primary" size="lg" className="mt-5 w-full" disabled>
            <Lock className="size-4" /> Open option
          </Button>
          <p className="mt-3 text-xs leading-relaxed text-faint">
            Opening isn&apos;t live on testnet yet. The size above is read from the pool right now and follows every
            trade.
          </p>
        </Panel>
      </div>
    </div>
  );
}

function Delta({ value, suffix = "" }: { value: number; suffix?: string }) {
  if (Math.abs(value) < 0.005) return <span className="text-faint">No change{suffix}</span>;
  const up = value > 0;
  const Icon = up ? ArrowUpRight : ArrowDownRight;
  return (
    <span className={cn("inline-flex items-center gap-1", up ? "text-active" : "text-lapsed")}>
      <Icon className="size-3.5" />
      {up ? "+" : "−"}
      {formatUsd(Math.abs(value))}
      <span className="text-faint">{suffix}</span>
    </span>
  );
}

function ResizeRow({ resize }: { resize: Resize }) {
  return (
    <li className="grid grid-cols-[auto_minmax(0,1fr)_auto] items-baseline gap-x-4 gap-y-1 border-b border-line py-3 last:border-none">
      <a
        href={resize.hash ? `${explorer}/tx/${resize.hash}` : undefined}
        target="_blank"
        rel="noopener noreferrer"
        className="tnum w-24 text-[0.7rem] text-faint hover:text-text"
        title="View the trade"
      >
        #{resize.block.toString()}
      </a>
      <span className="text-[0.8125rem]">
        Trade at <span className="tnum">{formatPrice(resize.price)}</span>
        {resize.newBand ? (
          <span className="ml-2 rounded-full border border-pulse/40 bg-pulse/10 px-2 py-0.5 text-[0.68rem] font-medium text-pulse">
            New band
          </span>
        ) : null}
      </span>
      <span className="tnum text-right text-sm">
        {formatUsd(resize.value)}
        <span className="block text-[0.7rem]">{resize.delta !== undefined ? <Delta value={resize.delta} /> : <span className="text-faint">first shown</span>}</span>
      </span>
    </li>
  );
}
