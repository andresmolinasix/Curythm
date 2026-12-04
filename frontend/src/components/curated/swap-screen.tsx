"use client";

import { ArrowDownUp, Info, Timer, Zap } from "lucide-react";
import { useState } from "react";
import { maxUint256, type Abi, type Hex } from "viem";
import { useAccount, useBalance, useReadContract } from "wagmi";
import { AmountField, SourceNote, Step } from "@/components/curated/parts";
import { TxStatus } from "@/components/tx-status";
import { Button, PageHeader, Panel, Row } from "@/components/ui";
import { WalletControl } from "@/components/wallet-control";
import { poolSwapTestAbi, strategyManagerAbi, testUsdcAbi } from "@/lib/curated/abis";
import { CURATED_ADDRESSES, IS_FIXTURE, isConfigured } from "@/lib/curated/addresses";
import {
  FEE_REASON,
  MAX_ORACLE_AGE_S,
  SURCHARGE_WINDOW_S,
  WAD,
  deviationBps,
  formatPips,
  safeParseUnits,
} from "@/lib/curated/math";
import { useFixture } from "@/lib/curated/store";
import type { ActivityEntry, FeeQuote, LastMove, SwapClassified } from "@/lib/curated/types";
import { useCuratedWrite } from "@/lib/curated/useCuratedWrite";
import { useFeeQuote, useSwapActivity } from "@/lib/curated/useFeeQuote";
import { useOracle } from "@/lib/curated/useOracle";
import { useVault } from "@/lib/curated/useVault";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatEth, formatUsdc } from "@/lib/protocol/format";
import { formatPrice } from "@/lib/protocol/poolMath";
import { cn } from "@/lib/utils";

/** v4 TickMath bounds: the price limit of an exact-input swap that may cross any tick. */
const MIN_SQRT_PRICE_PLUS_1 = 4295128740n;
const MAX_SQRT_PRICE_MINUS_1 = 1461446703485210103287273052203988822378723970341n;
const EMPTY_HOOK_DATA: Hex = "0x";

function moveLabel(m: LastMove) {
  const sign = m.direction > 0n ? "+" : m.direction < 0n ? "−" : "";
  return `${sign}${m.sizeBps.toString()} bps`;
}

/** The fee in plain words, from `quoteFee`'s reason code and the oracle's last move. */
function explain(q: FeeQuote, zeroForOne: boolean, m: LastMove | undefined, age: number | undefined, left: number) {
  const move = m && age !== undefined ? `${moveLabel(m)}, ${age} s ago` : undefined;
  switch (q.reason) {
    case FEE_REASON.SURCHARGED:
      return {
        title: "Surcharged",
        text: `You're trading in the direction of the last price move${move ? ` (${move})` : ""}.${left > 0 ? ` Window closes in ${left} s.` : ""}`,
      };
    case FEE_REASON.ORACLE_FAILED:
      return { title: "Base fee", text: "The oracle couldn't be read, so the hook fails open to the base fee." };
    case FEE_REASON.ORACLE_STALE:
      return { title: "Base fee", text: `The oracle price is older than ${MAX_ORACLE_AGE_S} s, so the hook fails open to the base fee.` };
    case FEE_REASON.TRIGGER_FAILED:
      return { title: "Base fee", text: "The surcharge trigger couldn't be read, so the hook fails open to the base fee." };
    case FEE_REASON.SURCHARGE_PAUSED:
      return { title: "Base fee", text: "The guardian has paused the surcharge: every swap pays the base fee." };
    default: {
      if (left > 0 && m && m.direction !== 0n) {
        const withMove = (m.direction > 0n && !zeroForOne) || (m.direction < 0n && zeroForOne);
        if (!withMove) return { title: "Base fee", text: `You're trading against the last price move (${move}), so no surcharge.` };
      }
      return { title: "Base fee", text: `No price move above 5 bps in the last ${SURCHARGE_WINDOW_S} s.` };
    }
  }
}

function SurchargeTimeline({ age, left, move }: { age?: number; left: number; move?: LastMove }) {
  const elapsed = left > 0 && age !== undefined ? Math.min(age, SURCHARGE_WINDOW_S) : SURCHARGE_WINDOW_S;
  const pct = (elapsed / SURCHARGE_WINDOW_S) * 100;
  return (
    <div>
      <div className="relative h-8" role="img" aria-label={left > 0 ? `Surcharge window open, ${left} seconds left` : "Surcharge window closed"}>
        <div className="absolute inset-x-0 top-1/2 h-px -translate-y-1/2 bg-line-strong" />
        <div
          className={cn("absolute left-0 top-1/2 h-2 -translate-y-1/2 rounded-full transition-[width] duration-200", left > 0 ? "bg-partial/80" : "bg-line-strong")}
          style={{ width: `${pct}%` }}
        />
        {Array.from({ length: SURCHARGE_WINDOW_S + 1 }, (_, i) => (
          <span key={i} className="absolute top-1/2 h-2.5 w-px -translate-y-1/2 bg-line-strong" style={{ left: `${(i / SURCHARGE_WINDOW_S) * 100}%` }} />
        ))}
        <div className="absolute inset-y-0 w-0.5 -translate-x-1/2 rounded-full bg-pulse" style={{ left: `${pct}%` }}>
          <span className="absolute -top-0.5 left-1/2 size-2 -translate-x-1/2 rotate-45 rounded-[2px] bg-pulse" />
        </div>
      </div>
      <div className="tnum mt-1 flex justify-between text-[0.7rem] text-faint">
        <span>Move {move ? moveLabel(move) : ""} · 0 s</span>
        <span>{SURCHARGE_WINDOW_S} s · window closes</span>
      </div>
    </div>
  );
}

function SwapRow({ entry }: { entry: ActivityEntry }) {
  const e = entry.event as SwapClassified & { kind: "SwapClassified" };
  const buy = !e.zeroForOne;
  const paid = buy ? `${formatUsdc(-e.amount1)}` : `${formatEth(-e.amount0)} ETH`;
  const got = buy ? `${formatEth(e.amount0)} ETH` : `${formatUsdc(e.amount1)}`;
  const mult = Number((e.multiplierWad * 10n) / WAD) / 10;
  return (
    <li className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 border-b border-line px-5 py-3 text-[0.8125rem] last:border-none sm:grid-cols-[4rem_minmax(0,1fr)_auto_auto]">
      <span className="tnum hidden text-[0.7rem] text-faint sm:block">{entry.label ?? `#${entry.block.toString()}`}</span>
      <span className="min-w-0">
        <span className="font-medium">{buy ? "Buy ETH" : "Sell ETH"}</span>
        <span className="tnum ml-2 text-muted">
          {paid} → {got}
        </span>
      </span>
      <span className="tnum text-right">{formatPips(e.feePips)}</span>
      <span
        className={cn(
          "col-span-2 inline-flex w-fit items-center gap-1.5 justify-self-start rounded-full border border-current/25 bg-current/[0.06] px-2 py-0.5 text-xs font-medium sm:col-span-1 sm:justify-self-end",
          e.flagged ? "text-partial" : "text-muted",
        )}
      >
        <span className={cn("size-1.5 rounded-full", e.flagged ? "bg-partial" : "bg-suspended")} />
        {e.flagged ? `Surcharged ×${mult.toFixed(1)}` : "Base"}
      </span>
    </li>
  );
}

export function SwapScreen() {
  const { world, dispatch } = useFixture();
  const { address } = useAccount();
  const o = useOracle();
  const vault = useVault();
  const swaps = useSwapActivity();

  const [buy, setBuy] = useState(true);
  const [buyText, setBuyText] = useState("2000");
  const [sellText, setSellText] = useState("0.5");
  const zeroForOne = !buy;
  const text = buy ? buyText : sellText;
  const amountIn = safeParseUnits(text, buy ? 6 : 18);
  const amountSpecified = amountIn > 0n ? -amountIn : -1n; // v4: negative = exact input

  const q = useFeeQuote(zeroForOne, amountSpecified);
  const qBuy = useFeeQuote(false, -1n);
  const qSell = useFeeQuote(true, -1n);

  // --- Balances -----------------------------------------------------------------
  const chainEth = useBalance({ address, chainId: unichainSepolia.id, query: { enabled: !IS_FIXTURE && Boolean(address), refetchInterval: 6000 } });
  const routerAllowance = useReadContract({
    address: CURATED_ADDRESSES.usdc,
    abi: testUsdcAbi,
    functionName: "allowance",
    args: address ? [address, CURATED_ADDRESSES.swapRouter] : undefined,
    query: { enabled: !IS_FIXTURE && Boolean(address), refetchInterval: 6000 },
  });
  const poolKey = useReadContract({
    address: CURATED_ADDRESSES.strategy,
    abi: strategyManagerAbi,
    functionName: "poolKey",
    query: { enabled: !IS_FIXTURE && isConfigured("strategy"), staleTime: Infinity },
  });
  const ethBal = IS_FIXTURE ? world.wallet.eth : chainEth.data?.value ?? 0n;
  const usdcBal = IS_FIXTURE ? world.wallet.usdc : vault.account.usdc;
  const allowance = IS_FIXTURE ? world.wallet.routerAllowance : routerAllowance.data ?? 0n;
  const ready = IS_FIXTURE || Boolean(address);

  // --- Quote → expected output (at the pool price, before price impact) ------------
  const price = o.poolPrice ?? o.oraclePrice;
  const priceMicro = price ? BigInt(Math.round(price * 1e6)) : 0n;
  const feePips = q.quote?.feePips ?? 0;
  const feeIn = (amountIn * BigInt(feePips)) / 1_000_000n;
  const netIn = amountIn - feeIn;
  const out = priceMicro > 0n ? (buy ? (netIn * 10n ** 18n) / priceMicro : (netIn * priceMicro) / 10n ** 18n) : 0n;
  const feeUsdc = buy ? feeIn : (feeIn * priceMicro) / 10n ** 18n;
  const words = q.quote ? explain(q.quote, zeroForOne, q.lastMove, q.moveAgeSeconds, q.secondsLeft) : undefined;
  const surcharged = q.quote?.reason === FEE_REASON.SURCHARGED;
  const dev = o.oraclePrice && o.poolPrice ? deviationBps(o.poolPrice, o.oraclePrice) : undefined;

  // --- Writes ------------------------------------------------------------------------
  const approve = useCuratedWrite();
  const swap = useCuratedWrite();
  const needsApproval = buy && allowance < amountIn;
  const routerMissing = !IS_FIXTURE && !isConfigured("swapRouter");

  let blocker: string | null = null;
  if (routerMissing) blocker = "Set NEXT_PUBLIC_CURATED_SWAP_ROUTER to swap";
  else if (amountIn === 0n) blocker = `Enter a ${buy ? "USDC" : "ETH"} amount`;
  else if (buy ? amountIn > usdcBal : amountIn > ethBal) blocker = `Not enough ${buy ? "USDC" : "ETH"}`;
  else if (!q.quote || !price) blocker = "Reading the fee…";
  else if (needsApproval) blocker = "Approve USDC first";

  const handleApprove = () =>
    approve.run({
      chain: { address: CURATED_ADDRESSES.usdc, abi: testUsdcAbi as Abi, functionName: "approve", args: [CURATED_ADDRESSES.swapRouter, maxUint256] },
      simulate: () => dispatch({ type: "approveRouter", amount: maxUint256 }),
      onConfirmed: () => void routerAllowance.refetch(),
    });

  const handleSwap = () => {
    const quote = q.quote;
    if (!quote) return;
    const record: SwapClassified = {
      zeroForOne,
      amount0: buy ? out : -amountIn,
      amount1: buy ? -amountIn : out,
      feePips: quote.feePips,
      multiplierWad: quote.multiplierWad,
      flagged: quote.multiplierWad > WAD,
      oracleAge: BigInt(o.ageSeconds ?? 0),
      reason: quote.reason,
    };
    swap.run({
      chain: {
        address: CURATED_ADDRESSES.swapRouter,
        abi: poolSwapTestAbi as Abi,
        functionName: "swap",
        args: [
          poolKey.data,
          { zeroForOne, amountSpecified: -amountIn, sqrtPriceLimitX96: zeroForOne ? MIN_SQRT_PRICE_PLUS_1 : MAX_SQRT_PRICE_MINUS_1 },
          { takeClaims: false, settleUsingBurn: false },
          EMPTY_HOOK_DATA,
        ],
        value: zeroForOne ? amountIn : 0n,
      },
      simulate: () => dispatch({ type: "swap", record, feeUsdc }),
      onConfirmed: () => {
        vault.refetch();
        void chainEth.refetch();
      },
    });
  };

  return (
    <div className="space-y-6">
      <PageHeader
        title="Swap"
        description="Trade ETH and USDC in the curated pool. The fee is set per swap by the hook: 0.30% normally, ×2 for 12 s after a signed oracle move when you trade in the move's direction."
        actions={<SourceNote />}
      />

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)]">
        {/* Form */}
        <Panel title="Swap">
          <div role="radiogroup" aria-label="Direction" className="grid grid-cols-2 gap-1 rounded-full border border-line p-1">
            {[
              { value: true, label: "Buy ETH", sub: "USDC → ETH" },
              { value: false, label: "Sell ETH", sub: "ETH → USDC" },
            ].map((d) => (
              <button
                key={d.label}
                type="button"
                role="radio"
                aria-checked={buy === d.value}
                onClick={() => setBuy(d.value)}
                className={cn(
                  "flex h-10 items-center justify-center gap-2 rounded-full text-sm font-medium transition-colors",
                  buy === d.value ? "bg-lavender text-graphite" : "text-muted hover:text-text",
                )}
              >
                {d.label}
                <span className={cn("tnum hidden text-[0.68rem] font-normal sm:inline", buy === d.value ? "text-graphite/70" : "text-faint")}>{d.sub}</span>
              </button>
            ))}
          </div>

          <div className="mt-4 space-y-2">
            <AmountField
              key={buy ? "usdc" : "eth"}
              label={buy ? "USDC to spend" : "ETH to sell"}
              symbol={buy ? "USDC" : "ETH"}
              icon={buy ? "/tokens/usdc.png" : "/tokens/eth.png"}
              value={text}
              onChange={buy ? setBuyText : setSellText}
              decimals={buy ? 6 : 18}
              invalid={ready && (buy ? amountIn > usdcBal : amountIn > ethBal)}
              hint={ready ? `Balance ${buy ? `${formatUsdc(usdcBal).slice(1)} USDC` : `${formatEth(ethBal)} ETH`}` : undefined}
            />
            <div className="flex justify-center">
              <button
                type="button"
                onClick={() => setBuy((v) => !v)}
                className="inline-flex items-center gap-1.5 rounded-full border border-line px-3 py-1 text-xs text-muted hover:border-line-strong hover:text-text"
                aria-label="Switch direction"
              >
                <ArrowDownUp className="size-3.5" /> Switch
              </button>
            </div>
            <div className="rounded-xl border border-line bg-raised/40 px-4 py-3">
              <p className="eyebrow">You receive about</p>
              <p className="readout mt-1.5 text-[1.75rem]">
                {amountIn > 0n && q.quote && price ? (buy ? `${formatEth(out)} ETH` : formatUsdc(out)) : "—"}
              </p>
              <p className="mt-1 text-xs text-faint">After the fee, at the pool price, before price impact</p>
            </div>
          </div>

          <dl className="mt-5 divide-y divide-line border-t border-line">
            <Row label="Fee (quoteFee)" value={q.quote ? `${formatPips(q.quote.feePips)} · ${q.quote.feePips.toLocaleString("en-US")} pips` : "…"} />
            <Row label="Fee paid" value={amountIn > 0n && q.quote ? `≈ ${formatUsdc(feeUsdc)}` : "—"} />
            <Row label="Pool price" value={o.poolPrice !== undefined ? formatPrice(o.poolPrice) : "…"} />
          </dl>

          <div className="mt-5 border-t border-line pt-5">
            {!ready ? (
              <div className="space-y-3">
                <p className="text-sm text-muted">Connect MetaMask to swap.</p>
                <WalletControl block />
              </div>
            ) : (
              <ol className="space-y-3">
                {buy ? (
                  <Step
                    n={1}
                    title="Let the swap router move your USDC"
                    done={!needsApproval}
                    current={needsApproval && amountIn > 0n}
                    action={
                      <Button size="sm" variant="primary" onClick={handleApprove} disabled={approve.busy || routerMissing}>
                        Approve USDC
                      </Button>
                    }
                    status={
                      <TxStatus
                        isPending={approve.isPending}
                        isConfirming={approve.isConfirming}
                        isSuccess={false}
                        hash={approve.hash}
                        error={approve.error}
                        successText=""
                      />
                    }
                  />
                ) : null}
                <li>
                  <Button variant="primary" size="lg" className="w-full" onClick={handleSwap} disabled={Boolean(blocker) || swap.busy}>
                    {swap.busy ? "Swapping…" : blocker ?? `${buy ? "Buy ETH" : "Sell ETH"} · pay ${q.quote ? formatPips(q.quote.feePips) : "…"}`}
                  </Button>
                  <div className="mt-3">
                    <TxStatus
                      isPending={swap.isPending}
                      isConfirming={swap.isConfirming}
                      isSuccess={swap.isSuccess}
                      hash={swap.hash}
                      error={swap.error}
                      successText={IS_FIXTURE ? "Swap simulated: the fee went to the vault's position" : "Swap confirmed"}
                    />
                  </div>
                </li>
              </ol>
            )}
          </div>
        </Panel>

        {/* Live quote */}
        <div className="space-y-6">
          <section
            aria-live="polite"
            className={cn("rise rounded-2xl p-5 sm:p-6", surcharged ? "surface border-partial/40" : "on-light")}
          >
            <div className="flex items-center justify-between gap-3">
              <h2 className="text-sm font-semibold tracking-[-0.01em]">Fee for this swap</h2>
              <span className={cn("inline-flex items-center gap-1.5 text-xs font-medium", surcharged ? "text-partial" : "text-active")}>
                {surcharged ? <Zap className="size-3.5" /> : <span className="size-2 rounded-full bg-active" />}
                {words?.title ?? "Reading…"}
              </span>
            </div>
            <div className="mt-4 flex items-end gap-4">
              <p className={cn("readout text-[3rem]", surcharged && "text-partial")}>{q.quote ? formatPips(q.quote.feePips) : "…"}</p>
              {q.quote ? (
                <p className="tnum pb-1.5 text-sm text-muted">×{(Number((q.quote.multiplierWad * 100n) / WAD) / 100).toFixed(2)} of base</p>
              ) : null}
            </div>
            <p className="mt-3 text-sm leading-relaxed text-muted">{words?.text ?? " "}</p>
          </section>

          <Panel
            title="Surcharge window"
            aside={
              <span className={cn("tnum inline-flex items-center gap-1.5 text-xs font-medium", q.secondsLeft > 0 ? "text-partial" : "text-muted")}>
                <Timer className="size-3.5" />
                {q.secondsLeft > 0 ? `Closes in ${q.secondsLeft} s` : "Closed"}
              </span>
            }
          >
            <SurchargeTimeline age={q.moveAgeSeconds} left={q.secondsLeft} move={q.lastMove} />
            <div className="mt-5 grid grid-cols-2 gap-3">
              {[
                { label: "Buy ETH", qq: qBuy.quote },
                { label: "Sell ETH", qq: qSell.quote },
              ].map(({ label, qq }) => (
                <div key={label} className={cn("rounded-xl border px-4 py-3", qq?.reason === FEE_REASON.SURCHARGED ? "border-partial/40 bg-partial/10" : "border-line")}>
                  <p className="eyebrow">{label} now</p>
                  <p className={cn("readout mt-1.5 text-[1.375rem]", qq?.reason === FEE_REASON.SURCHARGED && "text-partial")}>
                    {qq ? formatPips(qq.feePips) : "…"}
                  </p>
                </div>
              ))}
            </div>
            <dl className="mt-4 divide-y divide-line border-t border-line">
              <Row label="Last oracle move" value={q.lastMove && q.lastMove.direction !== 0n ? `${moveLabel(q.lastMove)} · ${q.moveAgeSeconds ?? "…"} s ago` : "None recorded"} />
              <Row label="Oracle price" value={o.oraclePrice !== undefined ? formatPrice(o.oraclePrice) : "…"} />
              <Row
                label="Pool price"
                value={o.poolPrice !== undefined ? `${formatPrice(o.poolPrice)}${dev !== undefined ? ` · ${dev >= 0 ? "+" : ""}${dev.toFixed(1)} bps vs oracle` : ""}` : "…"}
              />
            </dl>

            {IS_FIXTURE ? (
              <div className="mt-5 border-t border-line pt-5">
                <p className="eyebrow">Replay the demo</p>
                <div className="mt-2 flex flex-wrap gap-2">
                  <Button size="sm" variant="primary" onClick={() => dispatch({ type: "move", direction: 1n, sizeBps: 7n, atMs: Date.now() })}>
                    +7 bps up-move now
                  </Button>
                  <Button size="sm" onClick={() => dispatch({ type: "move", direction: -1n, sizeBps: 7n, atMs: Date.now() })}>
                    −7 bps down-move now
                  </Button>
                  <Button size="sm" variant="ghost" onClick={() => dispatch({ type: "expireMove", atMs: Date.now() - (SURCHARGE_WINDOW_S + 1) * 1000 })}>
                    Jump 12 s later
                  </Button>
                </div>
                <p className="mt-2 flex items-start gap-2 text-xs leading-relaxed text-faint">
                  <Info className="mt-px size-3.5 shrink-0" />
                  After a +7 bps up-move, buying ETH quotes 0.60% and selling 0.30%. Once 12 s pass, both quote 0.30%.
                </p>
              </div>
            ) : null}
          </Panel>
        </div>
      </div>

      <Panel
        title="Recent swaps"
        flush
        aside={
          <span className="inline-flex items-center gap-1.5 text-xs text-muted">
            <span className={cn("size-1.5 rounded-full", swaps.status === "live" ? "live-dot bg-active" : swaps.status === "error" ? "bg-lapsed" : "bg-faint")} />
            {IS_FIXTURE ? "Demo run" : swaps.status === "live" ? "Live" : swaps.status === "error" ? "Can't reach the network" : "Loading"}
          </span>
        }
      >
        {swaps.entries.length === 0 ? (
          <p className="p-4 text-sm text-muted sm:p-5">{swaps.status === "loading" ? "Loading recent swaps…" : "No swaps in the last few hours."}</p>
        ) : (
          <ol className="max-h-[26rem] overflow-y-auto">
            {swaps.entries.map((entry) => (
              <SwapRow key={entry.key} entry={entry} />
            ))}
          </ol>
        )}
      </Panel>
    </div>
  );
}
