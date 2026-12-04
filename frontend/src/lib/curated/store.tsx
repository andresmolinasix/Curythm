"use client";

import { createContext, useContext, useReducer } from "react";
import {
  FIXTURE_FEES,
  FIXTURE_FRESH_WALLET,
  FIXTURE_HISTORY,
  FIXTURE_MOVE,
  FIXTURE_NAV,
  FIXTURE_ORACLE_PRICE,
  FIXTURE_POOL_TICK,
  FIXTURE_POSITION,
  FIXTURE_SQRT_PRICE_X96,
  FIXTURE_VAULT,
  FIXTURE_WALLET,
} from "./fixtures";
import { previewDeposit, previewRedeem } from "./math";
import type { ActivityEntry, Position, SwapClassified } from "./types";

/**
 * Fixture mode: one local "world" shared by the three screens, so a deposit on
 * the Vault screen shows up in the buffer on the Strategy screen and a swap's
 * fee lands in NAV. Writes update it after a simulated confirmation.
 */
export interface FixtureWorld {
  scenario: "depositor" | "fresh";
  wallet: { shares: bigint; usdc: bigint; eth: bigint; vaultAllowance: bigint; routerAllowance: bigint };
  totalSupply: bigint;
  depositCap: bigint;
  bufferTargetBps: bigint;
  depositsPaused: boolean;
  positionValue: bigint;
  idleUsdc: bigint;
  idleEthValue: bigint;
  position: Position;
  oraclePrice: bigint;
  poolSqrtPriceX96: bigint;
  poolTick: number;
  /** When the last > 5 bps move happened (ms). null: 4 s before the page opened. */
  lastMoveAtMs: number | null;
  moveDirection: bigint;
  moveSizeBps: bigint;
  /** Demo switch: the strategy's NAV guard trips (stale oracle / pool-vs-oracle deviation). */
  guardTripped: boolean;
  flaggedFeesUsdc: bigint;
  unflaggedFeesUsdc: bigint;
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
  | { type: "scenario"; scenario: FixtureWorld["scenario"] };

function initialWorld(scenario: FixtureWorld["scenario"] = "depositor"): FixtureWorld {
  const wallet = scenario === "fresh" ? FIXTURE_FRESH_WALLET : FIXTURE_WALLET;
  return {
    scenario,
    wallet: { ...wallet },
    ...FIXTURE_VAULT,
    positionValue: FIXTURE_NAV.positionValue,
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
    activity: FIXTURE_HISTORY,
    seq: 0,
  };
}

export function fixtureNavTotal(w: FixtureWorld): bigint {
  return w.positionValue + w.idleUsdc + w.idleEthValue;
}

function log(w: FixtureWorld, event: ActivityEntry["event"]): Pick<FixtureWorld, "activity" | "seq"> {
  const seq = w.seq + 1;
  return { seq, activity: [...w.activity, { key: `you-${seq}`, block: 100n + BigInt(seq), label: "You", event }] };
}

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
      // Amounts are the swapper's side: negative = paid in.
      const flaggedFee = r.flagged ? a.feeUsdc : 0n;
      return {
        ...w,
        wallet: {
          ...w.wallet,
          eth: w.wallet.eth + r.amount0,
          usdc: w.wallet.usdc + r.amount1,
          routerAllowance: r.zeroForOne ? w.wallet.routerAllowance : w.wallet.routerAllowance + r.amount1,
        },
        // The LP fee accrues to the vault's position (uncollected fees count in positionValue).
        positionValue: w.positionValue + a.feeUsdc,
        flaggedFeesUsdc: w.flaggedFeesUsdc + flaggedFee,
        unflaggedFeesUsdc: w.unflaggedFeesUsdc + (a.feeUsdc - flaggedFee),
        ...log(w, { kind: "SwapClassified", ...r }),
      };
    }
    case "move":
      return { ...w, lastMoveAtMs: a.atMs, moveDirection: a.direction, moveSizeBps: a.sizeBps };
    case "expireMove":
      return { ...w, lastMoveAtMs: a.atMs };
    case "guard":
      return { ...w, guardTripped: a.tripped };
    case "depositsPaused":
      return { ...w, depositsPaused: a.paused };
    case "scenario":
      return initialWorld(a.scenario);
  }
}

const FixtureContext = createContext<{ world: FixtureWorld; dispatch: (a: FixtureAction) => void } | null>(null);

/** Holds the fixture world for every curated page. Harmless (unused) in chain mode. */
export function CuratedFixtureProvider({ children }: { children: React.ReactNode }) {
  const [world, dispatch] = useReducer(reducer, undefined, () => initialWorld());
  return <FixtureContext.Provider value={{ world, dispatch }}>{children}</FixtureContext.Provider>;
}

export function useFixture() {
  const ctx = useContext(FixtureContext);
  if (!ctx) throw new Error("useFixture must be used inside CuratedFixtureProvider");
  return ctx;
}
