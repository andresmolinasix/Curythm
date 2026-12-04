"use client";

import Image from "next/image";
import Link from "next/link";
import { Check, Droplets, Link2, Link2Off } from "lucide-react";
import { useEffect, useMemo, useState } from "react";
import {
  useAccount,
  useBalance,
  useReadContract,
  useWaitForTransactionReceipt,
} from "wagmi";
import {
  decodeEventLog,
  encodeAbiParameters,
  formatUnits,
  maxUint160,
  maxUint256,
  maxUint48,
  parseEther,
  parseUnits,
  type Hex,
} from "viem";
import { PositionCard } from "@/components/position-card";
import { TxStatus } from "@/components/tx-status";
import { Button, PageHeader, Panel, Row } from "@/components/ui";
import { WalletControl, useWalletReady } from "@/components/wallet-control";
import { mockUsdcAbi, permit2Abi, v4PositionManagerAbi } from "@/lib/protocol/abis";
import {
  MOCK_USDC_ADDRESS,
  NEW_POSITION_TICK_LOWER,
  NEW_POSITION_TICK_UPPER,
  PERMIT2_ADDRESS,
  PRIMARY_POOL_KEY,
  V4_POSITION_MANAGER_ADDRESS,
  type KnownPosition,
} from "@/lib/protocol/addresses";
import { unichainSepolia } from "@/lib/protocol/chain";
import { formatEth, formatUsdc } from "@/lib/protocol/format";
import {
  SQRT_PRICE_AT_TICK_LOWER,
  SQRT_PRICE_AT_TICK_UPPER,
  getLiquidityForAmounts,
} from "@/lib/protocol/liquidityMath";
import { formatPrice, pairedAmount1, tickToPrice } from "@/lib/protocol/poolMath";
import { useGuardedWrite } from "@/lib/protocol/useGuardedWrite";
import { usePoolState } from "@/lib/protocol/usePoolState";
import { usePositions } from "@/lib/protocol/usePositions";
import { cn } from "@/lib/utils";

const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000" as const;
const FAUCET_AMOUNT = parseUnits("1000", 6);

// MINT_POSITION, SETTLE_PAIR, SWEEP, SWEEP (Uniswap v4 periphery Actions).
const MINT_ACTIONS: Hex = "0x020d1414";

function safeParse(value: string, decimals: number): bigint {
  try {
    return value ? parseUnits(value, decimals) : 0n;
  } catch {
    return 0n;
  }
}

export default function OpenPositionPage() {
  const { address } = useAccount();
  const ready = useWalletReady();
  const { addPosition } = usePositions();
  const { sqrtPriceX96, tick } = usePoolState();

  const [ethAmount, setEthAmount] = useState("0.0001");
  const [manualUsdc, setManualUsdc] = useState("100");
  const [paired, setPaired] = useState(true);
  const [enroll, setEnroll] = useState(true);
  const [opened, setOpened] = useState<KnownPosition | null>(null);

  // --- Balances and allowances -------------------------------------------------

  const owner = address ?? ZERO_ADDRESS;
  const enabled = Boolean(address);

  const ethBalance = useBalance({
    address,
    chainId: unichainSepolia.id,
    query: { enabled, refetchInterval: 6000 },
  });
  const usdcBalance = useReadContract({
    address: MOCK_USDC_ADDRESS,
    abi: mockUsdcAbi,
    functionName: "balanceOf",
    args: [owner],
    query: { enabled, refetchInterval: 6000 },
  });
  const usdcAllowance = useReadContract({
    address: MOCK_USDC_ADDRESS,
    abi: mockUsdcAbi,
    functionName: "allowance",
    args: [owner, PERMIT2_ADDRESS],
    query: { enabled, refetchInterval: 6000 },
  });
  const permit2Allowance = useReadContract({
    address: PERMIT2_ADDRESS,
    abi: permit2Abi,
    functionName: "allowance",
    args: [owner, MOCK_USDC_ADDRESS, V4_POSITION_MANAGER_ADDRESS],
    query: { enabled, refetchInterval: 6000 },
  });

  // --- Amounts -------------------------------------------------------------------

  const ethWei = useMemo(() => {
    try {
      return ethAmount ? parseEther(ethAmount) : 0n;
    } catch {
      return 0n;
    }
  }, [ethAmount]);

  const pairedUsdcRaw = useMemo(() => {
    if (!sqrtPriceX96 || ethWei === 0n) return 0n;
    const needed = pairedAmount1(sqrtPriceX96, SQRT_PRICE_AT_TICK_LOWER, SQRT_PRICE_AT_TICK_UPPER, ethWei);
    return needed === null ? 0n : needed + 1n; // round up so the paired side never limits liquidity
  }, [sqrtPriceX96, ethWei]);

  const usdcRaw = paired ? pairedUsdcRaw : safeParse(manualUsdc, 6);
  const usdcDisplay = paired ? (pairedUsdcRaw ? formatUnits(pairedUsdcRaw, 6) : "") : manualUsdc;

  const amount0Max = ethWei + 1n;
  const amount1Max = usdcRaw + 1n;

  // Only compute liquidity from the real pool price; never from a fallback.
  const liquidity = useMemo(() => {
    if (!sqrtPriceX96) return 0n;
    return getLiquidityForAmounts(sqrtPriceX96, SQRT_PRICE_AT_TICK_LOWER, SQRT_PRICE_AT_TICK_UPPER, ethWei, usdcRaw);
  }, [sqrtPriceX96, ethWei, usdcRaw]);

  const lacksEth = ready && ethBalance.data !== undefined && amount0Max > ethBalance.data.value;
  const lacksUsdc = ready && usdcBalance.data !== undefined && usdcRaw > usdcBalance.data;

  // --- Calldata ------------------------------------------------------------------

  const unlockData: Hex = useMemo(() => {
    const recipient = address ?? ZERO_ADDRESS;
    const hookData: Hex = enroll && address ? encodeAbiParameters([{ type: "address" }], [address]) : "0x";

    const mintParams = encodeAbiParameters(
      [
        {
          type: "tuple",
          components: [
            { name: "currency0", type: "address" },
            { name: "currency1", type: "address" },
            { name: "fee", type: "uint24" },
            { name: "tickSpacing", type: "int24" },
            { name: "hooks", type: "address" },
          ],
        },
        { type: "int24" },
        { type: "int24" },
        { type: "uint256" },
        { type: "uint128" },
        { type: "uint128" },
        { type: "address" },
        { type: "bytes" },
      ],
      [PRIMARY_POOL_KEY, NEW_POSITION_TICK_LOWER, NEW_POSITION_TICK_UPPER, liquidity, amount0Max, amount1Max, recipient, hookData],
    );
    const pair = encodeAbiParameters([{ type: "address" }, { type: "address" }], [PRIMARY_POOL_KEY.currency0, PRIMARY_POOL_KEY.currency1]);
    const sweep0 = encodeAbiParameters([{ type: "address" }, { type: "address" }], [PRIMARY_POOL_KEY.currency0, recipient]);
    const sweep1 = encodeAbiParameters([{ type: "address" }, { type: "address" }], [PRIMARY_POOL_KEY.currency1, recipient]);

    return encodeAbiParameters([{ type: "bytes" }, { type: "bytes[]" }], [MINT_ACTIONS, [mintParams, pair, sweep0, sweep1]]);
  }, [address, enroll, liquidity, amount0Max, amount1Max]);

  // --- Writes --------------------------------------------------------------------

  // Each write checks the network, simulates the call and adds a gas margin before MetaMask opens.
  const approveUsdc = useGuardedWrite();
  const approvePermit2 = useGuardedWrite();
  const openTx = useGuardedWrite();
  const faucet = useGuardedWrite();

  const approveUsdcReceipt = useWaitForTransactionReceipt({ hash: approveUsdc.data, chainId: unichainSepolia.id });
  const approvePermit2Receipt = useWaitForTransactionReceipt({ hash: approvePermit2.data, chainId: unichainSepolia.id });
  const openReceipt = useWaitForTransactionReceipt({ hash: openTx.data, chainId: unichainSepolia.id });
  const faucetReceipt = useWaitForTransactionReceipt({ hash: faucet.data, chainId: unichainSepolia.id });

  useEffect(() => {
    if (approveUsdcReceipt.isSuccess) usdcAllowance.refetch();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [approveUsdcReceipt.isSuccess]);

  useEffect(() => {
    if (approvePermit2Receipt.isSuccess) permit2Allowance.refetch();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [approvePermit2Receipt.isSuccess]);

  useEffect(() => {
    if (faucetReceipt.isSuccess) usdcBalance.refetch();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [faucetReceipt.isSuccess]);

  useEffect(() => {
    const receipt = openReceipt.data;
    if (!receipt || !address) return;

    for (const log of receipt.logs) {
      if (log.address.toLowerCase() !== V4_POSITION_MANAGER_ADDRESS.toLowerCase()) continue;
      try {
        const decoded = decodeEventLog({ abi: v4PositionManagerAbi, eventName: "Transfer", data: log.data, topics: log.topics });
        if (decoded.args.from === ZERO_ADDRESS && decoded.args.to.toLowerCase() === address.toLowerCase()) {
          const position: KnownPosition = {
            tokenId: decoded.args.tokenId,
            tickLower: NEW_POSITION_TICK_LOWER,
            tickUpper: NEW_POSITION_TICK_UPPER,
            label: `Position #${decoded.args.tokenId}`,
          };
          addPosition(position);
          setOpened(position);
          break;
        }
      } catch {
        continue;
      }
    }
    ethBalance.refetch();
    usdcBalance.refetch();
    usdcAllowance.refetch();
    permit2Allowance.refetch();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [openReceipt.data, address]);

  // --- Step state ----------------------------------------------------------------

  const nowSeconds = BigInt(Math.floor(Date.now() / 1000));
  const step1Done = (usdcAllowance.data ?? 0n) >= amount1Max;
  const step2Done =
    (permit2Allowance.data?.[0] ?? 0n) >= amount1Max && BigInt(permit2Allowance.data?.[1] ?? 0) > nowSeconds;
  const amountsValid = ethWei > 0n && usdcRaw > 0n && liquidity > 0n;

  const send = (fn: () => void) => fn();

  const handleApproveUsdc = () =>
    send(() =>
      approveUsdc.writeContract({
        address: MOCK_USDC_ADDRESS,
        abi: mockUsdcAbi,
        functionName: "approve",
        args: [PERMIT2_ADDRESS, maxUint256],
        chainId: unichainSepolia.id,
      }),
    );

  const handleApprovePermit2 = () =>
    send(() =>
      approvePermit2.writeContract({
        address: PERMIT2_ADDRESS,
        abi: permit2Abi,
        functionName: "approve",
        args: [MOCK_USDC_ADDRESS, V4_POSITION_MANAGER_ADDRESS, maxUint160, Number(maxUint48)],
        chainId: unichainSepolia.id,
      }),
    );

  const handleOpen = () =>
    send(() =>
      openTx.writeContract({
        address: V4_POSITION_MANAGER_ADDRESS,
        abi: v4PositionManagerAbi,
        functionName: "modifyLiquidities",
        args: [unlockData, BigInt(Math.floor(Date.now() / 1000) + 1200)],
        value: amount0Max,
        chainId: unichainSepolia.id,
      }),
    );

  const handleFaucet = () =>
    send(() => {
      if (!address) return;
      faucet.writeContract({
        address: MOCK_USDC_ADDRESS,
        abi: mockUsdcAbi,
        functionName: "mint",
        args: [address, FAUCET_AMOUNT],
        chainId: unichainSepolia.id,
      });
    });

  const openBusy = openTx.isPending || openReceipt.isLoading;
  let openBlocker: string | null = null;
  if (!sqrtPriceX96) openBlocker = "Reading pool price…";
  else if (!amountsValid) openBlocker = "Enter an ETH amount";
  else if (lacksEth) openBlocker = "Not enough ETH";
  else if (lacksUsdc) openBlocker = "Not enough USDC";
  else if (!step1Done || !step2Done) openBlocker = "Finish the approvals first";

  return (
    <div className="space-y-6">
      <PageHeader
        title="Open a position"
        back={<Link href="/positions" className="hover:text-text">← My positions</Link>}
        description="Deposit ETH and USDC into the pool across a wide range. With coverage on, your wallet pays the premium and the reserve covers impermanent loss."
      />

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.15fr)_minmax(0,1fr)]">
        {/* Left: amounts and coverage */}
        <div className="space-y-6">
          <Panel title="Deposit">
            <div className="space-y-2">
              <AmountInput
                symbol="ETH"
                icon="/tokens/eth.png"
                value={ethAmount}
                onChange={setEthAmount}
                balance={ethBalance.data ? `${formatEth(ethBalance.data.value)} ETH` : undefined}
                invalid={lacksEth}
              />
              <div className="flex justify-center">
                <button
                  type="button"
                  onClick={() => {
                    if (paired && pairedUsdcRaw) setManualUsdc(formatUnits(pairedUsdcRaw, 6));
                    setPaired((v) => !v);
                  }}
                  className="inline-flex items-center gap-1.5 rounded-full border border-line px-3 py-1 text-xs text-muted hover:border-line-strong hover:text-text"
                  aria-pressed={paired}
                >
                  {paired ? <Link2 className="size-3.5 text-accent-ink" /> : <Link2Off className="size-3.5" />}
                  {paired ? "USDC matched to pool price" : "USDC set by hand"}
                </button>
              </div>
              <AmountInput
                symbol="USDC"
                icon="/tokens/usdc.png"
                value={usdcDisplay}
                onChange={(v) => {
                  setPaired(false);
                  setManualUsdc(v);
                }}
                balance={usdcBalance.data !== undefined ? `${formatUsdc(usdcBalance.data).slice(1)} USDC` : undefined}
                invalid={lacksUsdc}
              />
            </div>

            {ready ? (
              <div className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-xl bg-raised/60 px-4 py-3">
                <p className="text-sm text-muted">Test network USDC is free.</p>
                <Button size="sm" onClick={handleFaucet} disabled={faucet.isPending || faucetReceipt.isLoading}>
                  <Droplets className="size-3.5" /> Get 1,000 test USDC
                </Button>
                <div className="basis-full empty:hidden">
                  <TxStatus
                    isPending={faucet.isPending}
                    isConfirming={faucetReceipt.isLoading}
                    isSuccess={faucetReceipt.isSuccess}
                    hash={faucet.data}
                    error={faucet.error}
                    successText="1,000 test USDC sent to your wallet"
                  />
                </div>
              </div>
            ) : null}

            <dl className="mt-5 divide-y divide-line border-t border-line">
              <Row
                label="Price range (USDC per ETH)"
                value={`${formatPrice(tickToPrice(NEW_POSITION_TICK_LOWER))} – ${formatPrice(tickToPrice(NEW_POSITION_TICK_UPPER))}`}
              />
              <Row label="Pool price now" value={tick !== undefined ? `${formatPrice(tickToPrice(tick))} · tick ${tick}` : "…"} />
              <Row label="Liquidity added" value={liquidity > 0n ? liquidity.toLocaleString("en-US") : "—"} />
            </dl>
          </Panel>

          <Panel title="Coverage">
            <label
              className={cn(
                "flex cursor-pointer items-start gap-4 rounded-xl border p-4 transition-colors has-[:focus-visible]:outline has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-accent",
                enroll ? "border-accent/40 bg-accent/[0.06]" : "border-line",
              )}
            >
              <input type="checkbox" checked={enroll} onChange={(e) => setEnroll(e.target.checked)} className="peer sr-only" />
              <span
                aria-hidden
                className={cn(
                  "relative mt-0.5 h-5 w-9 shrink-0 rounded-full transition-colors",
                  enroll ? "bg-accent" : "bg-line-strong",
                )}
              >
                <span
                  className={cn(
                    "absolute top-0.5 size-4 rounded-full bg-white transition-transform",
                    enroll ? "translate-x-[1.125rem]" : "translate-x-0.5",
                  )}
                />
              </span>
              <span>
                <span className="block font-medium">Cover this position against impermanent loss</span>
                <span className="mt-1 block text-sm text-muted">
                  {enroll
                    ? "Your wallet is recorded as the payer. The position starts with coverage active and a coverage amount based on its size."
                    : "No payer is recorded. The position opens with coverage suspended; you can renew it later from My positions."}
                </span>
              </span>
            </label>
          </Panel>
        </div>

        {/* Right: the three transactions, in order */}
        <Panel title="Confirm in your wallet" className="self-start">
          {!ready ? (
            <div className="space-y-3">
              <p className="text-sm text-muted">Connect MetaMask to approve and open the position. If it isn&apos;t on Unichain Sepolia yet, MetaMask asks to add the network.</p>
              <WalletControl block />
            </div>
          ) : (
            <ol className="space-y-3">
              <Step
                n={1}
                title="Let Permit2 move your USDC"
                done={step1Done}
                current={!step1Done}
                action={
                  <Button size="sm" variant="primary" onClick={handleApproveUsdc} disabled={approveUsdc.isPending || approveUsdcReceipt.isLoading}>
                    Approve USDC
                  </Button>
                }
                status={
                  <TxStatus
                    isPending={approveUsdc.isPending}
                    isConfirming={approveUsdcReceipt.isLoading}
                    isSuccess={false}
                    hash={approveUsdc.data}
                    error={approveUsdc.error}
                    successText=""
                  />
                }
              />
              <Step
                n={2}
                title="Let the position manager use that approval"
                done={step2Done}
                current={step1Done && !step2Done}
                action={
                  <Button size="sm" variant="primary" onClick={handleApprovePermit2} disabled={approvePermit2.isPending || approvePermit2Receipt.isLoading}>
                    Approve in Permit2
                  </Button>
                }
                status={
                  <TxStatus
                    isPending={approvePermit2.isPending}
                    isConfirming={approvePermit2Receipt.isLoading}
                    isSuccess={false}
                    hash={approvePermit2.data}
                    error={approvePermit2.error}
                    successText=""
                  />
                }
              />
              <Step
                n={3}
                title="Open the position"
                done={Boolean(opened)}
                current={step1Done && step2Done && !opened}
              />
              <li>
                <Button
                  variant="primary"
                  size="lg"
                  className="w-full"
                  onClick={handleOpen}
                  disabled={Boolean(openBlocker) || openBusy}
                >
                  {openBusy ? "Opening position…" : openBlocker ?? (enroll ? "Open covered position" : "Open position")}
                </Button>
                <div className="mt-3">
                  <TxStatus
                    isPending={openTx.isPending}
                    isConfirming={openReceipt.isLoading}
                    isSuccess={openReceipt.isSuccess}
                    hash={openTx.data}
                    error={openTx.error ?? (openReceipt.data?.status === "reverted" ? new Error("The transaction reverted.") : undefined)}
                    successText={opened ? `Position #${opened.tokenId} opened` : "Position opened"}
                  />
                </div>
              </li>
            </ol>
          )}
        </Panel>
      </div>

      {opened ? (
        <section className="space-y-3">
          <h2 className="text-base font-semibold tracking-tight">Your new position</h2>
          <div className="grid gap-4 lg:grid-cols-2">
            <PositionCard position={opened} />
          </div>
        </section>
      ) : null}
    </div>
  );
}

function AmountInput({
  symbol,
  icon,
  value,
  onChange,
  balance,
  invalid,
}: {
  symbol: string;
  icon: string;
  value: string;
  onChange: (value: string) => void;
  balance?: string;
  invalid?: boolean;
}) {
  return (
    <div className={cn("rounded-xl border bg-ink/70 px-4 py-3 transition-colors focus-within:border-accent focus-within:bg-ink", invalid ? "border-lapsed/60" : "border-line-strong hover:border-line-strong/80")}>
      <div className="flex items-center gap-3">
        <input
          aria-label={`${symbol} amount`}
          inputMode="decimal"
          value={value}
          placeholder="0"
          onChange={(e) => {
            const v = e.target.value.replace(",", ".");
            if (/^\d*\.?\d*$/.test(v)) onChange(v);
          }}
          className="readout min-w-0 flex-1 bg-transparent text-[1.75rem] outline-none! placeholder:text-faint"
        />
        <span className="flex items-center gap-2 rounded-full bg-raised py-1 pl-1 pr-3 text-sm font-medium">
          <Image src={icon} alt="" width={22} height={22} className="rounded-full" />
          {symbol}
        </span>
      </div>
      <p className={cn("tnum mt-1 text-right tnum text-xs", invalid ? "text-lapsed" : "text-faint")}>
        {balance ? `Balance ${balance}` : " "}
      </p>
    </div>
  );
}

function Step({
  n,
  title,
  done,
  current,
  action,
  status,
}: {
  n: number;
  title: string;
  done: boolean;
  current: boolean;
  action?: React.ReactNode;
  status?: React.ReactNode;
}) {
  return (
    <li
      className={cn(
        "rounded-xl border px-4 py-3 transition-colors",
        current ? "border-accent/40 bg-accent/[0.06]" : done ? "border-active/20" : "border-line",
      )}
    >
      <div className="flex items-center gap-3">
        <span
          className={cn(
            "grid size-6 shrink-0 place-items-center rounded-full text-xs font-medium",
            done ? "bg-active/15 text-active" : current ? "bg-accent text-on-accent" : "bg-raised text-faint",
          )}
        >
          {done ? <Check className="size-3.5" /> : n}
        </span>
        <span className={cn("flex-1 text-sm", done ? "text-muted" : "text-text")}>{title}</span>
        {current && action ? action : null}
      </div>
      {status ? <div className="mt-2 pl-9 empty:hidden">{status}</div> : null}
    </li>
  );
}
