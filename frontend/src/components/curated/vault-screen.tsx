"use client";

import Link from "next/link";
import { Droplets, Info } from "lucide-react";
import { useState } from "react";
import { formatUnits, parseUnits, type Abi } from "viem";
import { useAccount } from "wagmi";
import { DemoControls } from "@/components/curated/demo-controls";
import { ActivityList, AmountField, GuardNotice, SourceNote, Step } from "@/components/curated/parts";
import { TxStatus } from "@/components/tx-status";
import { Button, PageHeader, Panel, Row, Stat } from "@/components/ui";
import { WalletControl } from "@/components/wallet-control";
import { curatedVaultAbi, testUsdcAbi } from "@/lib/curated/abis";
import { CURATED_ADDRESSES, IS_FIXTURE } from "@/lib/curated/addresses";
import {
  BPS,
  HAIRCUT_BPS,
  SHARE_DECIMALS,
  formatBpsPct,
  formatShares,
  safeParseUnits,
  sharePrice,
  valueAtNav,
} from "@/lib/curated/math";
import { useFixture } from "@/lib/curated/store";
import { useCuratedWrite } from "@/lib/curated/useCuratedWrite";
import { useVault, useVaultPreview } from "@/lib/curated/useVault";
import { formatUsdc } from "@/lib/protocol/format";
import { cn } from "@/lib/utils";

const FAUCET_AMOUNT = parseUnits("1000", 6);
const PICKS = [10, 25, 50, 100] as const;

export function VaultScreen() {
  const vault = useVault();
  const { dispatch } = useFixture();
  const { address } = useAccount();
  const ready = IS_FIXTURE || vault.account.connected;
  const guard = vault.status === "guard";

  const [depositText, setDepositText] = useState("1000");
  const [redeemText, setRedeemText] = useState("");

  const approve = useCuratedWrite();
  const deposit = useCuratedWrite();
  const redeem = useCuratedWrite();
  const faucet = useCuratedWrite();

  const { account } = vault;
  const nav = vault.totalAssets;
  const supply = vault.totalSupply ?? 0n;

  // --- Deposit ------------------------------------------------------------------
  const assets = safeParseUnits(depositText, 6);
  const sharesOut = useVaultPreview("deposit", assets);
  // Priced at NAV × (1 + h): the part of the deposit that stays with existing holders.
  const entryHaircut = (assets * HAIRCUT_BPS) / (BPS + HAIRCUT_BPS);
  // The contract stores "no cap" as a huge number (type(uint256).max); anything above 1e15 USDC means uncapped.
  const uncapped = vault.depositCap !== undefined && vault.depositCap >= 10n ** 21n;
  const room = nav !== undefined && vault.depositCap !== undefined ? (vault.depositCap > nav ? vault.depositCap - nav : 0n) : undefined;
  const approved = assets > 0n && account.allowance >= assets;

  let depositBlocker: string | null = null;
  if (guard) depositBlocker = "Paused by the price safety guard";
  else if (vault.depositsPaused) depositBlocker = "Deposits are paused";
  else if (assets === 0n) depositBlocker = "Enter a USDC amount";
  else if (assets > account.usdc) depositBlocker = "Not enough USDC";
  else if (room !== undefined && assets > room) depositBlocker = "Above the deposit cap";
  else if (!approved) depositBlocker = "Approve USDC first";

  const handleApprove = () =>
    approve.run({
      chain: { address: CURATED_ADDRESSES.usdc, abi: testUsdcAbi as Abi, functionName: "approve", args: [CURATED_ADDRESSES.vault, assets] },
      simulate: () => dispatch({ type: "approveVault", amount: assets }),
      onConfirmed: () => {
        deposit.reset();
        vault.refetch();
      },
    });

  const handleDeposit = () =>
    deposit.run({
      chain: { address: CURATED_ADDRESSES.vault, abi: curatedVaultAbi as Abi, functionName: "deposit", args: [assets, address] },
      simulate: () => dispatch({ type: "deposit", assets }),
      onConfirmed: () => {
        approve.reset();
        vault.refetch();
      },
    });

  const handleFaucet = () =>
    faucet.run({
      chain: { address: CURATED_ADDRESSES.usdc, abi: testUsdcAbi as Abi, functionName: "mint", args: [address, FAUCET_AMOUNT] },
      simulate: () => dispatch({ type: "faucet", amount: FAUCET_AMOUNT }),
      onConfirmed: vault.refetch,
    });

  // --- Redeem -------------------------------------------------------------------
  const sharesIn = safeParseUnits(redeemText, SHARE_DECIMALS);
  const assetsOut = useVaultPreview("redeem", sharesIn);
  const grossAtNav = nav !== undefined ? valueAtNav(sharesIn, nav, supply) : undefined;
  const exitHaircut = grossAtNav !== undefined && assetsOut !== undefined && grossAtNav > assetsOut ? grossAtNav - assetsOut : 0n;
  const aboveBuffer = sharesIn > 0n && sharesIn <= account.shares && sharesIn > account.maxRedeem;

  let redeemBlocker: string | null = null;
  if (guard) redeemBlocker = "Paused by the price safety guard";
  else if (account.shares === 0n) redeemBlocker = "No shares to redeem";
  else if (sharesIn === 0n) redeemBlocker = "Enter shares to redeem";
  else if (sharesIn > account.shares) redeemBlocker = "More than your shares";
  else if (aboveBuffer) redeemBlocker = "More than the buffer pays now";

  const handleRedeem = () =>
    redeem.run({
      chain: { address: CURATED_ADDRESSES.vault, abi: curatedVaultAbi as Abi, functionName: "redeem", args: [sharesIn, address, address] },
      simulate: () => dispatch({ type: "redeem", shares: sharesIn }),
      onConfirmed: () => {
        setRedeemText("");
        vault.refetch();
      },
    });

  const pick = (pct: number) => {
    const raw = pct === 100 ? account.shares : (account.shares * BigInt(pct)) / 100n;
    setRedeemText(raw > 0n ? formatUnits(raw, SHARE_DECIMALS) : "");
  };

  // --- Vault figures --------------------------------------------------------------
  const target = nav !== undefined && vault.bufferTargetBps !== undefined ? (nav * vault.bufferTargetBps) / BPS : undefined;
  const idle = vault.idleUsdc ?? 0n;
  const bufferPctOfNav = nav ? Number((idle * 10_000n) / nav) / 100 : 0;
  const targetPct = Number(vault.bufferTargetBps ?? 1500n) / 100;
  const scaleMax = targetPct * 2;
  const positionValue = nav !== undefined ? valueAtNav(account.shares, nav, supply) : undefined;
  const ownPct = supply > 0n ? Number((account.shares * 10_000n) / supply) / 100 : 0;
  const hasShares = account.shares > 0n;
  const dash = vault.status === "loading" ? "…" : "—";

  return (
    <div className="space-y-6">
      <PageHeader
        title="Vault"
        description="Deposit USDC and receive vault shares. The vault is the pool's only liquidity provider: the strategy runs the range and keeps a USDC buffer that pays redemptions instantly."
        actions={<SourceNote />}
      />

      {guard ? <GuardNotice what="Deposits and redemptions are paused, and NAV isn't shown." /> : null}
      {vault.status === "error" && !IS_FIXTURE ? (
        <p className="rounded-2xl border border-lapsed/40 bg-lapsed/10 px-5 py-4 text-sm text-lapsed">
          Can&apos;t read the vault. Check the NEXT_PUBLIC_CURATED_* addresses and the network.
        </p>
      ) : null}

      {/* Position and vault */}
      <div className="grid gap-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.25fr)]">
        <section className="on-light rise rounded-2xl p-5 sm:p-6" aria-labelledby="your-position">
          <div className="flex items-center justify-between gap-3">
            <h2 id="your-position" className="text-sm font-semibold tracking-[-0.01em]">
              Your position
            </h2>
            {hasShares ? <span className="tnum text-xs text-muted">{ownPct.toFixed(2)}% of the vault</span> : null}
          </div>
          {!ready ? (
            <div className="mt-4 space-y-3">
              <p className="text-sm text-muted">Connect MetaMask to see your shares.</p>
              <WalletControl block />
            </div>
          ) : hasShares ? (
            <div className="mt-5 grid grid-cols-1 gap-5 sm:grid-cols-3 lg:grid-cols-1 xl:grid-cols-3">
              <Stat label="Shares" value={formatShares(account.shares, 2)} hint={`${formatShares(account.shares)} exactly`} />
              <Stat
                label="Value at NAV"
                value={guard ? "Paused" : positionValue !== undefined ? formatUsdc(positionValue) : dash}
                hint={vault.totalAssets !== undefined && supply > 0n ? `1 share = $${sharePrice(vault.totalAssets, supply).toFixed(4)}` : undefined}
              />
              <Stat
                label="Redeemable now"
                value={guard ? "Paused" : formatUsdc(account.maxWithdraw)}
                hint="Capped by the idle buffer, after the 0.10% exit haircut"
              />
            </div>
          ) : (
            <div className="mt-5">
              <p className="readout text-[1.75rem]">No shares yet</p>
              <p className="mt-2 max-w-sm text-sm leading-relaxed text-muted">
                Deposit USDC below to get vault shares. Your share of NAV grows with the pool fees the strategy earns,
                including the surcharge on swaps that trade with a fresh price move.
              </p>
            </div>
          )}
        </section>

        <Panel
          title="Vault"
          aside={
            <span
              className={cn(
                "inline-flex items-center gap-1.5 text-xs font-medium",
                guard ? "text-partial" : vault.depositsPaused ? "text-lapsed" : "text-active",
              )}
            >
              <span className={cn("size-2 rounded-full", guard ? "bg-partial" : vault.depositsPaused ? "bg-lapsed" : "bg-active")} />
              {guard ? "Paused by price guard" : vault.depositsPaused ? "Deposits paused" : vault.status === "ready" ? "Open" : "…"}
            </span>
          }
        >
          <div className="grid grid-cols-2 gap-x-6 gap-y-5 xl:grid-cols-3">
            <Stat label="NAV (total assets)" value={guard ? "Paused" : nav !== undefined ? formatUsdc(nav) : dash} hint="Valued at the oracle price" />
            <Stat
              label="Share price"
              value={nav !== undefined && supply > 0n ? `$${sharePrice(nav, supply).toFixed(4)}` : guard ? "Paused" : dash}
              hint={`${formatShares(supply, 2)} shares`}
            />
            <Stat
              label="Deposit cap"
              value={vault.depositCap === undefined ? dash : uncapped ? "No cap" : formatUsdc(vault.depositCap)}
              hint={uncapped ? "Deposits are not limited" : room !== undefined ? `${formatUsdc(room)} of room left` : undefined}
            />
          </div>

          <div className="mt-5">
            <div className="mb-1.5 flex justify-between gap-3 text-xs text-muted">
              <span>Idle USDC buffer · pays redemptions instantly</span>
              <span className="tnum">{guard ? "—" : `${bufferPctOfNav.toFixed(1)}% of NAV`}</span>
            </div>
            <div
              className="relative h-2 overflow-hidden rounded-full bg-line"
              role="meter"
              aria-label="Idle buffer as a share of NAV"
              aria-valuemin={0}
              aria-valuemax={scaleMax}
              aria-valuenow={Number(bufferPctOfNav.toFixed(1))}
            >
              <div
                className="h-full rounded-full bg-gradient-to-r from-accent/60 to-accent transition-[width] duration-700"
                style={{ width: `${Math.min((bufferPctOfNav / scaleMax) * 100, 100)}%` }}
              />
              <span className="absolute inset-y-0 left-1/2 w-px bg-text/60" title={`Target ${targetPct}% of NAV`} />
            </div>
            <p className="tnum mt-1.5 text-[0.7rem] text-faint">
              {formatUsdc(idle)} idle · target {vault.bufferTargetBps !== undefined ? formatBpsPct(vault.bufferTargetBps) : "15%"}
              {target !== undefined ? ` (${formatUsdc(target)})` : ""}
              {target !== undefined && idle > target + target / 20n ? " · above target: the keeper deploys the excess" : ""}
            </p>
          </div>
        </Panel>
      </div>

      {/* Deposit and redeem */}
      <div className="grid gap-6 lg:grid-cols-2">
        <Panel title="Deposit USDC">
          <AmountField
            label="USDC to deposit"
            symbol="USDC"
            icon="/tokens/usdc.png"
            value={depositText}
            onChange={setDepositText}
            decimals={6}
            disabled={guard}
            invalid={ready && assets > account.usdc}
            hint={ready ? `Balance ${formatUsdc(account.usdc).slice(1)} USDC` : undefined}
          />

          {ready ? (
            <div className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-xl bg-raised/60 px-4 py-3">
              <p className="text-sm text-muted">Test network USDC is free.</p>
              <Button size="sm" onClick={handleFaucet} disabled={faucet.busy}>
                <Droplets className="size-3.5" /> Get 1,000 test USDC
              </Button>
              <div className="basis-full empty:hidden">
                <TxStatus
                  isPending={faucet.isPending}
                  isConfirming={faucet.isConfirming}
                  isSuccess={faucet.isSuccess}
                  hash={faucet.hash}
                  error={faucet.error}
                  successText="1,000 test USDC sent to your wallet"
                />
              </div>
            </div>
          ) : null}

          <dl className="mt-5 divide-y divide-line border-t border-line">
            <Row label="You receive (previewDeposit)" value={guard ? "—" : sharesOut !== undefined ? `${formatShares(sharesOut)} shares` : "…"} />
            <Row label="Value of those shares at NAV" value={guard ? "—" : formatUsdc(assets - entryHaircut)} />
            <Row
              label="Entry haircut 0.10%"
              value={<span className="text-muted">−{formatUsdc(entryHaircut)} · stays in the vault</span>}
            />
          </dl>
          <p className="mt-3 flex items-start gap-2 text-xs leading-relaxed text-faint">
            <Info className="mt-px size-3.5 shrink-0" />
            Shares are priced at NAV plus 0.10%, so a new deposit never dilutes existing holders. Your USDC waits in the
            buffer until the keeper deploys it into the range.
          </p>

          <div className="mt-5 border-t border-line pt-5">
            {!ready ? (
              <div className="space-y-3">
                <p className="text-sm text-muted">Connect MetaMask to deposit.</p>
                <WalletControl block />
              </div>
            ) : (
              <ol className="space-y-3">
                <Step
                  n={1}
                  title="Let the vault move your USDC"
                  done={approved}
                  current={!approved && assets > 0n && !guard}
                  action={
                    <Button size="sm" variant="primary" onClick={handleApprove} disabled={approve.busy || guard || vault.depositsPaused}>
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
                <Step n={2} title="Deposit and receive shares" done={deposit.isSuccess} current={approved && !deposit.isSuccess} />
                <li>
                  <Button
                    variant="primary"
                    size="lg"
                    className="w-full"
                    onClick={handleDeposit}
                    disabled={Boolean(depositBlocker) || deposit.busy}
                  >
                    {deposit.busy ? "Depositing…" : depositBlocker ?? `Deposit ${formatUsdc(assets)}`}
                  </Button>
                  <div className="mt-3">
                    <TxStatus
                      isPending={deposit.isPending}
                      isConfirming={deposit.isConfirming}
                      isSuccess={deposit.isSuccess}
                      hash={deposit.hash}
                      error={deposit.error}
                      successText={IS_FIXTURE ? "Deposit simulated: shares added" : "Deposit confirmed"}
                    />
                  </div>
                </li>
              </ol>
            )}
          </div>
        </Panel>

        <Panel title="Redeem shares">
          <AmountField
            label="Shares to redeem"
            symbol="Shares"
            value={redeemText}
            onChange={setRedeemText}
            decimals={SHARE_DECIMALS}
            disabled={guard || !hasShares}
            invalid={sharesIn > account.shares || aboveBuffer}
            hint={ready ? `You hold ${formatShares(account.shares)}` : undefined}
          />
          <div className="mt-2 flex flex-wrap gap-2" role="group" aria-label="Redeem a share of your position">
            {PICKS.map((pct) => (
              <Button key={pct} size="sm" variant="ghost" className="border border-line" onClick={() => pick(pct)} disabled={!hasShares || guard}>
                {pct === 100 ? "All" : `${pct}%`}
              </Button>
            ))}
          </div>

          <dl className="mt-5 divide-y divide-line border-t border-line">
            <Row label="You receive (previewRedeem)" value={guard ? "—" : assetsOut !== undefined ? formatUsdc(assetsOut) : "…"} />
            <Row label="Value at NAV" value={guard || grossAtNav === undefined ? "—" : formatUsdc(grossAtNav)} />
            <Row label="Exit haircut 0.10%" value={<span className="text-muted">−{formatUsdc(exitHaircut)} · stays in the vault</span>} />
            <Row
              label="Most you can redeem now (maxRedeem)"
              value={guard ? "—" : `${formatShares(account.maxRedeem)} shares`}
            />
          </dl>

          {aboveBuffer ? (
            <p role="status" className="mt-4 flex items-start gap-2 rounded-xl border border-partial/40 bg-partial/10 px-4 py-3 text-sm text-partial">
              <Info className="mt-0.5 size-4 shrink-0" />
              <span>
                Only the idle buffer pays instantly: up to {formatShares(account.maxRedeem)} shares ({formatUsdc(account.maxWithdraw)}) right
                now. The withdrawal queue for larger exits comes later.
              </span>
            </p>
          ) : null}

          <div className="mt-5 border-t border-line pt-5">
            {!ready ? (
              <WalletControl block />
            ) : (
              <>
                <Button variant="primary" size="lg" className="w-full" onClick={handleRedeem} disabled={Boolean(redeemBlocker) || redeem.busy}>
                  {redeem.busy ? "Redeeming…" : redeemBlocker ?? `Redeem for ${assetsOut !== undefined ? formatUsdc(assetsOut) : "…"}`}
                </Button>
                <div className="mt-3">
                  <TxStatus
                    isPending={redeem.isPending}
                    isConfirming={redeem.isConfirming}
                    isSuccess={redeem.isSuccess}
                    hash={redeem.hash}
                    error={redeem.error}
                    successText={IS_FIXTURE ? "Redemption simulated: USDC paid from the buffer" : "Redeemed"}
                  />
                </div>
              </>
            )}
          </div>
        </Panel>
      </div>

      <div className="grid gap-6 lg:grid-cols-[minmax(0,1.6fr)_minmax(0,1fr)]">
        <ActivityList
          title="Vault activity"
          entries={vault.activity}
          status={IS_FIXTURE ? "live" : vault.status === "error" ? "error" : "live"}
          empty="No deposits or redemptions in the last few hours."
        />
        {IS_FIXTURE ? (
          <DemoControls className="self-start" />
        ) : (
          <Panel title="Where the money is" className="self-start">
            <p className="text-sm leading-relaxed text-muted">
              NAV, the range and the buffer are on the <Link href="/strategy" className="text-accent-ink hover:underline">Strategy</Link> page.
            </p>
          </Panel>
        )}
      </div>
    </div>
  );
}
