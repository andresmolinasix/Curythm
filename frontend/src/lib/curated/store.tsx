"use client";

import { createContext, useContext, useEffect, useReducer } from "react";
import { parseEther, parseUnits } from "viem";
import { sqrtPriceX96ToPrice } from "@/lib/protocol/poolMath";
import {
  FIXTURE_BAND,
  FIXTURE_DELTA_BOOK,
  FIXTURE_FEES,
  FIXTURE_FIRST_POSITION,
  FIXTURE_FRESH_WALLET,
  FIXTURE_GENESIS_PRICE,
  FIXTURE_GENESIS_TICK,
  FIXTURE_HEDGE_REPORT,
  FIXTURE_HISTORY,
  FIXTURE_MOVE,
  FIXTURE_NAV,
  FIXTURE_ORACLE_PRICE,
  FIXTURE_POOL_TICK,
  FIXTURE_POSITION,
  FIXTURE_RANGE_CONFIG,
  FIXTURE_RISK,
  FIXTURE_SQRT_PRICE_X96,
  FIXTURE_VAULT,
  FIXTURE_WALLET,
} from "./fixtures";
import {
  ALERT,
  BASE_FEE_PIPS,
  BPS,
  FEE_REASON,
  MAX_ORACLE_AGE_S,
  MOVE_THRESHOLD_BPS,
  NAV_GUARD_DEVIATION_BPS,
  ORACLE_ALERT_AGE_S,
  ORACLE_MAX_CHANGE_BPS,
  ORACLE_QUORUM,
  ORACLE_RECOVERY_BPS_PER_S,
  POOL_ORACLE_ALERT_BPS,
  SET_BY,
  WAD,
  bandFor,
  deviationBps,
  liquidityForValue,
  lpAmounts,
  oraclePriceToNumber,
  previewDeposit,
  previewRedeem,
  priceToSqrtX96,
  priceToTick,
  quoteFeeFixture,
  sqrtAtTick,
  targetRangeFor,
  toRaw,
} from "./math";
import type { ActivityEntry, CuratedEvent, HedgeReport, Position, SwapClassified } from "./types";

/**
 * Fixture mode: one local "world" shared by the curated screens, so a deposit on
 * the Vault screen shows up in the buffer on the Strategy screen, a swap's fee
 * lands in NAV, and a stale oracle pauses NAV everywhere. Writes update it after
 * a simulated confirmation; the operator panel drives it step by step.
 */
export interface FixtureWorld {
  scenario: "depositor" | "fresh";
  wallet: { shares: bigint; usdc: bigint; eth: bigint; vaultAllowance: bigint; routerAllowance: bigint };
  totalSupply: bigint;
  depositCap: bigint;
  bufferTargetBps: bigint;
  depositsPaused: boolean;
  positionValue: bigint;
  /** Uncollected LP fees inside positionValue since the last deploy / re-centre (kept when the position is revalued). */
  positionFeesUsdc: bigint;
  idleUsdc: bigint;
  idleEthValue: bigint;
  position: Position;
  oraclePrice: bigint;
  /** Pool slot0 before the demo deviation offset. */
  poolSqrtPriceX96: bigint;
  poolTick: number;
  /** When the last > 5 bps move happened (ms). null: 4 s before the page opened. */
  lastMoveAtMs: number | null;
  moveDirection: bigint;
  moveSizeBps: bigint;
  /** Demo switch: the strategy's NAV guard trips (as if for any reason). */
  guardTripped: boolean;
  flaggedFeesUsdc: bigint;
  unflaggedFeesUsdc: bigint;
  // --- oracle and safety ---
  /** Time of the last accepted update when the signers stopped (ms). null: an update every second. */
  oracleFrozenAtMs: number | null;
  /** A4: an update rejected by the change bound and held (heldSince ≠ 0). */
  held: { sinceMs: number; price: bigint; changeBps: number; allowedBps: number; releaseAtMs: number; direction: bigint } | null;
  /** Demo: the pool price offset from its slot0, in bps. */
  poolOffsetBps: number;
  surchargePaused: boolean;
  /** SET_BY_* of the guardian's surcharge-off step and deposits flag. */
  surchargeSetBy: number;
  depositsSetBy: number;
  // --- RiskEngine and hedge ---
  swapCount: bigint;
  flaggedSwapCount: bigint;
  flaggedVolumeUsdc: bigint;
  unflaggedVolumeUsdc: bigint;
  oracleAlertCount: bigint;
  oracleStaleCount: bigint;
  failOpenCount: bigint;
  deltaBook: bigint;
  hedgePosition: bigint;
  hedgeBand: bigint;
  hedgeReport: HedgeReport | null;
  /** When the latest hedge report was made (ms). null: 105 s before the page opened. */
  reportAtMs: number | null;
  /** Last step of the 8-step demo the world reflects (0 = before step 1). */
  demoStep: number;
  activity: ActivityEntry[];
  seq: number;
}

export type FixtureAction =
  | { type: "approveVault"; amount: bigint }
  | { type: "deposit"; assets: bigint }
  | { type: "redeem"; shares: bigint }
  | { type: "faucet"; amount: bigint }
  | { type: "approveRouter"; amount: bigint }
  | { type: "swap"; record: SwapClassified; feeUsdc: bigint }
  | { type: "move"; direction: bigint; sizeBps: bigint; atMs: number }
  | { type: "expireMove"; atMs: number }
  | { type: "guard"; tripped: boolean }
  | { type: "depositsPaused"; paused: boolean }
  | { type: "scenario"; scenario: FixtureWorld["scenario"] }
  // oracle and safety demo controls
  | { type: "oracleFrozen"; atMs: number | null }
  | { type: "hold"; atMs: number; changeBps: number }
  | { type: "release"; atMs: number }
  | { type: "poolOffset"; bps: number }
  | { type: "surchargePaused"; paused: boolean }
  // operator (keeper steps)
  | { type: "push"; atMs: number; price: bigint }
  | { type: "deployIdle"; atMs: number }
  | { type: "pushOutOfRange"; atMs: number }
  | { type: "recentre"; atMs: number }
  | { type: "reportHedge"; atMs: number }
  | { type: "replayTo"; step: number; atMs: number }
  | { type: "replayStep"; step: number; atMs: number };

const usdc = (v: string) => parseUnits(v, 6);

function initialWorld(scenario: FixtureWorld["scenario"] = "depositor"): FixtureWorld {
  const wallet = scenario === "fresh" ? FIXTURE_FRESH_WALLET : FIXTURE_WALLET;
  return {
    scenario,
    wallet: { ...wallet },
    ...FIXTURE_VAULT,
    positionValue: FIXTURE_NAV.positionValue,
    positionFeesUsdc: 0n,
    idleUsdc: FIXTURE_NAV.idleUsdc,
    idleEthValue: FIXTURE_NAV.idleEthValue,
    position: FIXTURE_POSITION,
    oraclePrice: FIXTURE_ORACLE_PRICE,
    poolSqrtPriceX96: FIXTURE_SQRT_PRICE_X96,
    poolTick: FIXTURE_POOL_TICK,
    lastMoveAtMs: null,
    moveDirection: FIXTURE_MOVE.direction,
    moveSizeBps: FIXTURE_MOVE.sizeBps,
    guardTripped: false,
    ...FIXTURE_FEES,
    oracleFrozenAtMs: null,
    held: null,
    poolOffsetBps: 0,
    surchargePaused: false,
    surchargeSetBy: SET_BY.NONE,
    depositsSetBy: SET_BY.NONE,
    ...FIXTURE_RISK,
    deltaBook: FIXTURE_DELTA_BOOK,
    hedgePosition: FIXTURE_HEDGE_REPORT.position,
    hedgeBand: FIXTURE_BAND,
    hedgeReport: FIXTURE_HEDGE_REPORT,
    reportAtMs: null,
    demoStep: 7,
    activity: FIXTURE_HISTORY,
    seq: 0,
  };
}

// --- Derived readings (shared by the hooks) -------------------------------------------------------

export function fixtureNavTotal(w: FixtureWorld): bigint {
  return w.positionValue + w.idleUsdc + w.idleEthValue;
}

/** Seconds since the last accepted oracle update (the signers push every second while nothing is frozen). */
export function fixtureOracleAgeS(w: FixtureWorld, nowMs: number): number {
  if (w.oracleFrozenAtMs === null) return 0;
  return Math.max(0, Math.floor((nowMs - w.oracleFrozenAtMs) / 1000));
}

/** Pool price (USDC per ETH) including the demo deviation offset. */
export function fixturePoolPrice(w: FixtureWorld): number {
  return sqrtPriceX96ToPrice(w.poolSqrtPriceX96) * (1 + w.poolOffsetBps / 10_000);
}

export function fixturePoolSlot0(w: FixtureWorld): { sqrtPriceX96: bigint; tick: number } {
  if (w.poolOffsetBps === 0) return { sqrtPriceX96: w.poolSqrtPriceX96, tick: w.poolTick };
  const p = fixturePoolPrice(w);
  return { sqrtPriceX96: priceToSqrtX96(p), tick: priceToTick(p) };
}

export type GuardReason = "manual" | "stale" | "held" | "deviation";

/**
 * The strategy's NAV guard (`totalNav()` / `nav()` revert): oracle older than the max age, an update held by the
 * change bound (A4), or the pool more than 100 bps from the oracle. "manual" is the demo switch.
 */
export function fixtureGuard(w: FixtureWorld, nowMs: number): { tripped: boolean; reasons: GuardReason[] } {
  const reasons: GuardReason[] = [];
  if (w.guardTripped) reasons.push("manual");
  if (fixtureOracleAgeS(w, nowMs) > MAX_ORACLE_AGE_S) reasons.push("stale");
  if (w.held) reasons.push("held");
  const dev = deviationBps(fixturePoolPrice(w), oraclePriceToNumber(w.oraclePrice));
  if (Math.abs(dev) > Number(NAV_GUARD_DEVIATION_BPS)) reasons.push("deviation");
  return { tripped: reasons.length > 0, reasons };
}

// --- Reducer helpers --------------------------------------------------------------------------------

function log(w: FixtureWorld, event: CuratedEvent, label = "You"): Pick<FixtureWorld, "activity" | "seq"> {
  return logMany(w, [event], label);
}

function logMany(w: FixtureWorld, events: CuratedEvent[], label = "You"): Pick<FixtureWorld, "activity" | "seq"> {
  let seq = w.seq;
  const added = events.map((event) => {
    seq += 1;
    return { key: `you-${seq}`, block: 100n + BigInt(seq), label, event };
  });
  return { seq, activity: [...w.activity, ...added] };
}

const poolPriceOf = (w: FixtureWorld) => sqrtPriceX96ToPrice(w.poolSqrtPriceX96);

/** Revalue the position at the pool's amounts and the oracle price (NAV), and recompute Δ_book and the band. */
function revalue(w: FixtureWorld): FixtureWorld {
  const pool = poolPriceOf(w);
  const oracle = oraclePriceToNumber(w.oraclePrice);
  const { eth, usdc: u } = lpAmounts(w.position.liquidity, pool, w.position.tickLower, w.position.tickUpper);
  return {
    ...w,
    positionValue: toRaw(eth * oracle + u, 6) + w.positionFeesUsdc,
    deltaBook: toRaw(eth, 18),
    hedgeBand: bandFor(toRaw(eth * pool + u, 6)),
  };
}

/** The hook's afterSwap intent rule: |Δ_book + hedge| > band. */
function intentIfNeeded(w: FixtureWorld, atMs: number): CuratedEvent[] {
  const gap = w.deltaBook + w.hedgePosition;
  const abs = gap < 0n ? -gap : gap;
  if (abs <= w.hedgeBand) return [];
  return [
    {
      kind: "HedgeIntentRaised",
      source: "hook",
      intent: { deltaBook: w.deltaBook, hedgePosition: w.hedgePosition, gap, band: w.hedgeBand, timestamp: BigInt(Math.floor(atMs / 1000)) },
    },
  ];
}

/** RiskEngine.recordSwap counters, the hook's alerts and the LP fee for one swap. */
function recordSwap(w: FixtureWorld, r: SwapClassified, feeUsdc: bigint): { world: FixtureWorld; alerts: CuratedEvent[] } {
  const volume = r.amount1 < 0n ? -r.amount1 : r.amount1;
  const age = Number(r.oracleAge);
  const alerts: CuratedEvent[] = [];
  if (age > MAX_ORACLE_AGE_S) alerts.push({ kind: "Alert", code: ALERT.ORACLE_STALE, value: r.oracleAge });
  else if (age > ORACLE_ALERT_AGE_S) alerts.push({ kind: "Alert", code: ALERT.ORACLE_AGE, value: r.oracleAge });
  const dev = Math.abs(deviationBps(fixturePoolPrice(w), oraclePriceToNumber(w.oraclePrice)));
  if (dev > POOL_ORACLE_ALERT_BPS) alerts.push({ kind: "Alert", code: ALERT.POOL_ORACLE_DEVIATION, value: BigInt(Math.round(dev)) });
  return {
    alerts,
    world: {
      ...w,
      positionValue: w.positionValue + feeUsdc,
      positionFeesUsdc: w.positionFeesUsdc + feeUsdc,
      swapCount: w.swapCount + 1n,
      flaggedSwapCount: w.flaggedSwapCount + (r.flagged ? 1n : 0n),
      flaggedVolumeUsdc: w.flaggedVolumeUsdc + (r.flagged ? volume : 0n),
      unflaggedVolumeUsdc: w.unflaggedVolumeUsdc + (r.flagged ? 0n : volume),
      flaggedFeesUsdc: w.flaggedFeesUsdc + (r.flagged ? feeUsdc : 0n),
      unflaggedFeesUsdc: w.unflaggedFeesUsdc + (r.flagged ? 0n : feeUsdc),
      oracleAlertCount: w.oracleAlertCount + (age > ORACLE_ALERT_AGE_S ? 1n : 0n),
      oracleStaleCount: w.oracleStaleCount + (r.reason === FEE_REASON.ORACLE_STALE ? 1n : 0n),
    },
  };
}

/** Accept a signed price: store it, record a > 5 bps move, restart the 1 s heartbeat, clear any held update. */
function acceptPrice(w: FixtureWorld, price: bigint, atMs: number, label: string): FixtureWorld {
  const prev = w.oraclePrice;
  const diff = price > prev ? price - prev : prev - price;
  const changeBps = Number((diff * 10_000n * 100n) / prev) / 100;
  const isMove = changeBps > Number(MOVE_THRESHOLD_BPS);
  const next: FixtureWorld = {
    ...w,
    oraclePrice: price,
    oracleFrozenAtMs: null,
    held: null,
    ...(isMove
      ? { lastMoveAtMs: atMs, moveDirection: price > prev ? 1n : -1n, moveSizeBps: BigInt(Math.round(changeBps)) }
      : {}),
  };
  const valued = w.position.liquidity > 0n ? revalue(next) : next;
  return {
    ...valued,
    ...log(
      valued,
      {
        kind: "PriceUpdated",
        price,
        lastMoveDirection: valued.moveDirection,
        lastMoveSizeBps: valued.moveSizeBps,
        signerCount: BigInt(ORACLE_QUORUM),
      },
      label,
    ),
  };
}

// --- The 8-step replay (values of the lifecycle run; intermediate NAVs derived with L math) ------------

const historyOf = (step: number) => FIXTURE_HISTORY.filter((e) => e.block === BigInt(step));

function withHistory(w: FixtureWorld, step: number): FixtureWorld {
  return { ...w, demoStep: step, activity: [...w.activity, ...historyOf(step)] };
}

function genesis(w: FixtureWorld): FixtureWorld {
  const base = initialWorld(w.scenario);
  return {
    ...base,
    wallet: { shares: 0n, usdc: usdc("12500"), eth: parseEther("2"), vaultAllowance: 0n, routerAllowance: 0n },
    totalSupply: 0n,
    positionValue: 0n,
    idleUsdc: 0n,
    position: { ...FIXTURE_FIRST_POSITION, liquidity: 0n },
    oraclePrice: FIXTURE_GENESIS_PRICE,
    poolSqrtPriceX96: priceToSqrtX96(3203.5),
    poolTick: FIXTURE_GENESIS_TICK,
    moveDirection: 0n,
    moveSizeBps: 0n,
    flaggedFeesUsdc: 0n,
    unflaggedFeesUsdc: 0n,
    swapCount: 0n,
    flaggedSwapCount: 0n,
    flaggedVolumeUsdc: 0n,
    unflaggedVolumeUsdc: 0n,
    deltaBook: 0n,
    hedgePosition: 0n,
    hedgeBand: 0n,
    hedgeReport: null,
    demoStep: 0,
    activity: [],
  };
}

function replayStep(w: FixtureWorld, step: number, atMs: number): FixtureWorld {
  switch (step) {
    case 0:
      return genesis(w);
    case 1:
      return withHistory(
        {
          ...w,
          wallet: { ...w.wallet, shares: 9_990_009_990_009_990n, usdc: w.wallet.usdc - usdc("10000") },
          totalSupply: 9_990_009_990_009_990n,
          idleUsdc: usdc("10000"),
        },
        1,
      );
    case 2:
      // Derived: the range's value at 3,203.50 from L (8,495.75); Δ_book = the ETH bought.
      return withHistory(
        {
          ...w,
          position: FIXTURE_FIRST_POSITION,
          idleUsdc: usdc("1502.12"),
          positionValue: usdc("8495.75"),
          deltaBook: parseEther("1.326006"),
          hedgeBand: bandFor(usdc("8495.75")),
        },
        2,
      );
    case 3:
      return withHistory({ ...w, oraclePrice: parseUnits("3205.74", 18), lastMoveAtMs: atMs, moveDirection: 1n, moveSizeBps: 7n }, 3);
    case 4:
      // Derived: the pool price where the range holds the printed 1.210 ETH (3,216.83); value at the oracle + fees.
      return withHistory(
        {
          ...w,
          poolSqrtPriceX96: priceToSqrtX96(3216.833),
          poolTick: priceToTick(3216.833),
          flaggedFeesUsdc: usdc("12"),
          unflaggedFeesUsdc: usdc("4.8"),
          positionFeesUsdc: usdc("16.8"),
          positionValue: usdc("8516.03"),
          swapCount: 2n,
          flaggedSwapCount: 1n,
          flaggedVolumeUsdc: usdc("2000"),
          unflaggedVolumeUsdc: usdc("1595.2"),
          deltaBook: parseEther("1.21"),
          hedgeBand: parseEther("0.425"),
        },
        4,
      );
    case 5:
      return withHistory(w, 5);
    case 6:
      return withHistory(
        {
          ...w,
          hedgePosition: FIXTURE_HEDGE_REPORT.position,
          hedgeReport: { ...FIXTURE_HEDGE_REPORT, timestamp: BigInt(Math.floor(atMs / 1000)) },
          reportAtMs: atMs,
          poolSqrtPriceX96: priceToSqrtX96(3215.684),
          poolTick: priceToTick(3215.684),
          unflaggedFeesUsdc: usdc("4.896172"),
          positionFeesUsdc: usdc("16.896172"),
          positionValue: usdc("8516.03"),
          swapCount: 3n,
          unflaggedVolumeUsdc: usdc("1627.266096"),
          deltaBook: parseEther("1.21997"),
          hedgeBand: parseEther("0.425563"),
        },
        6,
      );
    case 7:
      return withHistory(
        {
          ...w,
          ...FIXTURE_FEES,
          ...FIXTURE_RISK,
          oraclePrice: FIXTURE_ORACLE_PRICE,
          lastMoveAtMs: atMs,
          moveDirection: 1n,
          moveSizeBps: 500n,
          poolSqrtPriceX96: FIXTURE_SQRT_PRICE_X96,
          poolTick: FIXTURE_POOL_TICK,
          position: FIXTURE_POSITION,
          positionValue: FIXTURE_NAV.positionValue,
          positionFeesUsdc: 0n,
          idleUsdc: FIXTURE_NAV.idleUsdc,
          deltaBook: FIXTURE_DELTA_BOOK,
          hedgeBand: FIXTURE_BAND,
        },
        7,
      );
    case 8: {
      const shares = w.wallet.shares / 10n;
      const assets = previewRedeem(shares, fixtureNavTotal(w), w.totalSupply);
      return {
        ...w,
        demoStep: 8,
        wallet: { ...w.wallet, usdc: w.wallet.usdc + assets, shares: w.wallet.shares - shares },
        totalSupply: w.totalSupply - shares,
        idleUsdc: w.idleUsdc - assets,
        ...log(w, { kind: "Withdraw", assets, shares }, "Step 8"),
      };
    }
    default:
      return w;
  }
}

// --- Reducer ------------------------------------------------------------------------------------------

function reducer(w: FixtureWorld, a: FixtureAction): FixtureWorld {
  switch (a.type) {
    case "approveVault":
      return { ...w, wallet: { ...w.wallet, vaultAllowance: a.amount } };
    case "approveRouter":
      return { ...w, wallet: { ...w.wallet, routerAllowance: a.amount } };
    case "faucet":
      return { ...w, wallet: { ...w.wallet, usdc: w.wallet.usdc + a.amount } };
    case "deposit": {
      const shares = previewDeposit(a.assets, fixtureNavTotal(w), w.totalSupply);
      return {
        ...w,
        wallet: {
          ...w.wallet,
          usdc: w.wallet.usdc - a.assets,
          shares: w.wallet.shares + shares,
          vaultAllowance: w.wallet.vaultAllowance - a.assets,
        },
        totalSupply: w.totalSupply + shares,
        // The vault forwards the USDC to the strategy; it stays idle until the next deploy.
        idleUsdc: w.idleUsdc + a.assets,
        ...log(w, { kind: "Deposit", assets: a.assets, shares }),
      };
    }
    case "redeem": {
      const assets = previewRedeem(a.shares, fixtureNavTotal(w), w.totalSupply);
      if (assets > w.idleUsdc || a.shares > w.wallet.shares) return w;
      return {
        ...w,
        wallet: { ...w.wallet, usdc: w.wallet.usdc + assets, shares: w.wallet.shares - a.shares },
        totalSupply: w.totalSupply - a.shares,
        idleUsdc: w.idleUsdc - assets,
        ...log(w, { kind: "Withdraw", assets, shares: a.shares }),
      };
    }
    case "swap": {
      const r = a.record;
      // Amounts are the swapper's side: negative = paid in. The LP fee accrues to the vault's position.
      const { world, alerts } = recordSwap(w, r, a.feeUsdc);
      const next: FixtureWorld = {
        ...world,
        wallet: {
          ...w.wallet,
          eth: w.wallet.eth + r.amount0,
          usdc: w.wallet.usdc + r.amount1,
          routerAllowance: r.zeroForOne ? w.wallet.routerAllowance : w.wallet.routerAllowance + r.amount1,
        },
      };
      return { ...next, ...logMany(next, [{ kind: "SwapClassified", ...r }, ...intentIfNeeded(next, 0), ...alerts]) };
    }
    case "move":
      return { ...w, lastMoveAtMs: a.atMs, moveDirection: a.direction, moveSizeBps: a.sizeBps };
    case "expireMove":
      return { ...w, lastMoveAtMs: a.atMs };
    case "guard":
      return { ...w, guardTripped: a.tripped };
    case "depositsPaused":
      return { ...w, depositsPaused: a.paused, depositsSetBy: a.paused ? SET_BY.MULTISIG : SET_BY.NONE };
    case "scenario":
      return initialWorld(a.scenario);

    // --- oracle and safety ---
    case "oracleFrozen":
      return a.atMs === null ? { ...w, oracleFrozenAtMs: null, held: null } : { ...w, oracleFrozenAtMs: a.atMs };
    case "hold":
      return reducer(w, { type: "push", atMs: a.atMs, price: (w.oraclePrice * (10_000n + BigInt(a.changeBps))) / 10_000n });
    case "release":
      return w.held ? acceptPrice(w, w.held.price, a.atMs, "Signers") : w;
    case "poolOffset":
      return { ...w, poolOffsetBps: a.bps };
    case "surchargePaused":
      return {
        ...w,
        surchargePaused: a.paused,
        surchargeSetBy: a.paused ? SET_BY.MULTISIG : SET_BY.NONE,
        ...log(w, { kind: "SurchargePausedSet", paused: a.paused }),
      };

    // --- operator ---
    case "push": {
      const prev = w.oraclePrice;
      const diff = a.price > prev ? a.price - prev : prev - a.price;
      const changeBps = Number((diff * 10_000n + prev - 1n) / prev);
      const lastAccepted = w.oracleFrozenAtMs ?? a.atMs - 1000;
      const dt = Math.max(1, Math.floor((a.atMs - lastAccepted) / 1000));
      const allowed = ORACLE_MAX_CHANGE_BPS + ORACLE_RECOVERY_BPS_PER_S * dt;
      if (changeBps > allowed) {
        // A4: held, not reverted. The signers keep signing; the bound grows 5 bps/s until it admits the price.
        const waitS = Math.ceil((changeBps - ORACLE_MAX_CHANGE_BPS) / ORACLE_RECOVERY_BPS_PER_S);
        return {
          ...w,
          oracleFrozenAtMs: lastAccepted,
          held: {
            sinceMs: w.held?.sinceMs ?? a.atMs,
            price: a.price,
            changeBps,
            allowedBps: allowed,
            releaseAtMs: lastAccepted + waitS * 1000,
            direction: a.price > prev ? 1n : -1n,
          },
          ...log(w, { kind: "UpdateHeld", price: a.price, changeBps: BigInt(changeBps), allowedBps: BigInt(allowed) }, "Operator"),
        };
      }
      return { ...acceptPrice(w, a.price, a.atMs, "Operator"), demoStep: Math.max(w.demoStep, 3) };
    }
    case "deployIdle": {
      const nav = fixtureNavTotal(w);
      const target = (nav * w.bufferTargetBps) / BPS;
      if (w.idleUsdc <= target) return w;
      const excess = w.idleUsdc - target;
      const oracle = oraclePriceToNumber(w.oraclePrice);
      const pool = poolPriceOf(w);
      const range =
        w.position.liquidity > 0n
          ? { tickLower: w.position.tickLower, tickUpper: w.position.tickUpper }
          : targetRangeFor(oracle, FIXTURE_RANGE_CONFIG.widthBelowBps, FIXTURE_RANGE_CONFIG.widthAboveBps);
      // Part of the USDC buys ETH on the venue at the oracle price − 5 bps, in the range's proportion at the pool price.
      const unit = lpAmounts(10n ** 18n, pool, range.tickLower, range.tickUpper);
      const ethShare = (unit.eth * pool) / (unit.eth * pool + unit.usdc);
      const ex = Number(excess) / 1e6;
      const ethBought = (ex * ethShare * 0.9995) / oracle;
      const value = ex - ex * ethShare * 0.0005;
      const added = liquidityForValue(value, pool, range.tickLower, range.tickUpper);
      const next = revalue({
        ...w,
        demoStep: Math.max(w.demoStep, 2),
        idleUsdc: target,
        position: { ...w.position, ...range, liquidity: w.position.liquidity + added },
      });
      return {
        ...next,
        ...log(next, { kind: "IdleDeployed", usdcIn: excess, ethBought: toRaw(ethBought, 18), liquidityAdded: added }, "Operator"),
      };
    }
    case "pushOutOfRange": {
      const p = w.position;
      const pool = poolPriceOf(w);
      const edge = p.tickUpper + 60;
      const sNow = Math.sqrt(pool / 1e12);
      const sEdge = sqrtAtTick(p.tickUpper);
      if (p.liquidity === 0n || sNow >= sEdge) return w;
      // A large trader buy with a price limit just above the range: it takes all the range's ETH.
      const age = fixtureOracleAgeS(w, a.atMs);
      const move = { timestamp: BigInt(Math.floor((w.lastMoveAtMs ?? a.atMs - 4000) / 1000)), direction: w.moveDirection, sizeBps: w.moveSizeBps };
      const q = quoteFeeFixture(false, move, Math.floor(a.atMs / 1000), w.surchargePaused, age);
      const net = (Number(p.liquidity) * (sEdge - sNow)) / 1e6;
      const gross = net / (1 - q.feePips / 1e6);
      const ethOut = lpAmounts(p.liquidity, pool, p.tickLower, p.tickUpper).eth;
      const record: SwapClassified = {
        zeroForOne: false,
        amount0: toRaw(ethOut, 18),
        amount1: -toRaw(gross, 6),
        feePips: q.feePips,
        multiplierWad: q.multiplierWad,
        flagged: q.multiplierWad > WAD,
        oracleAge: BigInt(age),
        reason: q.reason,
      };
      const edgePrice = Math.pow(1.0001, edge) * 1e12;
      const moved = revalue({ ...w, demoStep: Math.max(w.demoStep, 7), poolSqrtPriceX96: priceToSqrtX96(edgePrice), poolTick: edge });
      const { world, alerts } = recordSwap(moved, record, toRaw(gross - net, 6));
      return {
        ...world,
        ...logMany(
          world,
          [
            { kind: "SwapClassified", ...record },
            ...intentIfNeeded(world, a.atMs),
            { kind: "OutOfRange", tick: edge, tickLower: p.tickLower, tickUpper: p.tickUpper },
            ...alerts,
          ],
          "Operator",
        ),
      };
    }
    case "recentre": {
      const p = w.position;
      const inBand = w.poolTick >= p.tickLower && w.poolTick < p.tickUpper;
      if (inBand || p.liquidity === 0n) return w;
      const oracle = oraclePriceToNumber(w.oraclePrice);
      const pool = poolPriceOf(w);
      const old = lpAmounts(p.liquidity, pool, p.tickLower, p.tickUpper);
      const fees = Number(w.positionFeesUsdc) / 1e6;
      const range = targetRangeFor(oracle, FIXTURE_RANGE_CONFIG.widthBelowBps, FIXTURE_RANGE_CONFIG.widthAboveBps);
      // E2-lite: the empty pool is repriced to the oracle; the imbalance is swapped on the venue at oracle − 5 bps.
      const unit = lpAmounts(10n ** 18n, oracle, range.tickLower, range.tickUpper);
      const ethShare = (unit.eth * oracle) / (unit.eth * oracle + unit.usdc);
      const value = old.eth * oracle + old.usdc + fees;
      const ethTarget = (value * ethShare) / oracle;
      let swapIn: bigint;
      let swapOut: bigint;
      let cost: number;
      if (old.eth < ethTarget) {
        const usdcIn = (ethTarget - old.eth) * oracle;
        cost = usdcIn * 0.0005;
        swapIn = toRaw(usdcIn, 6);
        swapOut = toRaw((usdcIn * 0.9995) / oracle, 18);
      } else {
        const ethIn = old.eth - ethTarget;
        cost = ethIn * oracle * 0.0005;
        swapIn = toRaw(ethIn, 18);
        swapOut = toRaw(ethIn * oracle * 0.9995, 6);
      }
      const liquidity = liquidityForValue(value - cost, oracle, range.tickLower, range.tickUpper);
      const next = revalue({
        ...w,
        demoStep: Math.max(w.demoStep, 7),
        position: { ...p, ...range, liquidity },
        positionFeesUsdc: 0n,
        poolSqrtPriceX96: priceToSqrtX96(oracle),
        poolTick: priceToTick(oracle),
        poolOffsetBps: 0,
      });
      const gap = next.deltaBook + next.hedgePosition;
      return {
        ...next,
        ...logMany(
          next,
          [
            {
              kind: "Recentred",
              oldTickLower: p.tickLower,
              oldTickUpper: p.tickUpper,
              newTickLower: range.tickLower,
              newTickUpper: range.tickUpper,
              liquidity,
              method: 0,
              swapAmountIn: swapIn,
              swapAmountOut: swapOut,
            },
            {
              kind: "HedgeIntentRaised",
              source: "strategy",
              intent: { deltaBook: next.deltaBook, hedgePosition: next.hedgePosition, gap, band: next.hedgeBand, timestamp: BigInt(Math.floor(a.atMs / 1000)) },
            },
          ],
          "Operator",
        ),
      };
    }
    case "reportHedge": {
      const gap = w.deltaBook + w.hedgePosition;
      const position = w.hedgePosition - gap;
      const prev = w.hedgeReport;
      const report: HedgeReport = {
        position,
        equityUsdc: prev?.equityUsdc ?? usdc("500"),
        marginBalanceUsdc: prev?.marginBalanceUsdc ?? usdc("500"),
        fundingPaidUsdc: prev?.fundingPaidUsdc ?? 0n,
        cumulativeDepositsUsdc: prev?.cumulativeDepositsUsdc ?? usdc("500"),
        cumulativeWithdrawalsUsdc: prev?.cumulativeWithdrawalsUsdc ?? 0n,
        timestamp: BigInt(Math.floor(a.atMs / 1000)),
        nonce: (prev?.nonce ?? 0n) + 1n,
      };
      const next = { ...w, demoStep: Math.max(w.demoStep, 6), hedgePosition: position, hedgeReport: report, reportAtMs: a.atMs };
      return {
        ...next,
        ...logMany(next, [{ kind: "HedgeReported", ...report }, { kind: "HedgePositionSet", hedgePosition: position }], "Operator"),
      };
    }
    case "replayStep":
      return replayStep(w, a.step, a.atMs);
    case "replayTo": {
      let next = genesis(w);
      for (let s = 1; s <= a.step; s++) next = replayStep(next, s, a.atMs);
      return next;
    }
  }
}

const FixtureContext = createContext<{ world: FixtureWorld; dispatch: (a: FixtureAction) => void } | null>(null);

/** Holds the fixture world for every curated page. Harmless (unused) in chain mode. */
export function CuratedFixtureProvider({ children }: { children: React.ReactNode }) {
  const [world, dispatch] = useReducer(reducer, undefined, () => initialWorld());

  // A held update is admitted once the change bound has grown enough (150 bps + 5 bps/s since the last accepted one).
  const releaseAt = world.held?.releaseAtMs;
  useEffect(() => {
    if (releaseAt === undefined) return;
    const id = setTimeout(() => dispatch({ type: "release", atMs: Date.now() }), Math.max(0, releaseAt - Date.now()));
    return () => clearTimeout(id);
  }, [releaseAt]);

  return <FixtureContext.Provider value={{ world, dispatch }}>{children}</FixtureContext.Provider>;
}

export function useFixture() {
  const ctx = useContext(FixtureContext);
  if (!ctx) throw new Error("useFixture must be used inside CuratedFixtureProvider");
  return ctx;
}

/** What the base fee alone charges on a USDC volume (for the "extra from surcharges" figure). */
export const baseFeeOn = (volumeUsdc: bigint) => (volumeUsdc * BigInt(BASE_FEE_PIPS)) / 1_000_000n;
