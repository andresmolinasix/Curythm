/**
 * Server-only: the demo operator's keeper steps, run by the Next.js route handlers in `src/app/api/operator/`.
 * The browser never signs. Keys come from non-public env vars (OPERATOR_KEEPER_KEY, ORACLE_SIGNER_KEY_A/_B/_C) and
 * are never logged or returned. Every call refuses to run unless OPERATOR_ENABLED=1 and the RPC's chain id is 1301
 * (Unichain Sepolia) or 31337 (Anvil). Demo networks only, with throwaway keys.
 */
import {
  BaseError,
  createPublicClient,
  createWalletClient,
  defineChain,
  http,
  maxUint256,
  type Abi,
  type Address,
  type Chain,
  type Hex,
  type PublicClient,
} from "viem";
import { privateKeyToAccount, type PrivateKeyAccount } from "viem/accounts";
import {
  curatedHookAbi,
  hedgeReporterAbi,
  poolSwapTestAbi,
  priceOracleAbi,
  priceOracleSafetyAbi,
  riskEngineAbi,
  stateViewAbi,
  strategyKeeperAbi,
  strategyManagerAbi,
  testUsdcAbi,
  timeWindowTriggerAbi,
} from "./abis";
import { CURATED_ADDRESSES, ZERO_ADDRESS } from "./addresses";

export const OPERATOR_CHAIN_IDS = [1301, 31337] as const;

export class OperatorError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}

interface Ctx {
  chain: Chain;
  client: PublicClient;
  url: string;
}

/** Checks the switch and the chain; builds the clients. */
export async function operatorContext(): Promise<Ctx> {
  if (process.env.OPERATOR_ENABLED !== "1") {
    throw new OperatorError(403, "The operator routes are off. Set OPERATOR_ENABLED=1 in .env.local (demo network only).");
  }
  const url = process.env.OPERATOR_RPC_URL;
  if (!url) throw new OperatorError(503, "OPERATOR_RPC_URL is not set.");
  const probe = createPublicClient({ transport: http(url) });
  let chainId: number;
  try {
    chainId = await probe.getChainId();
  } catch {
    throw new OperatorError(502, "Can't reach OPERATOR_RPC_URL.");
  }
  if (!(OPERATOR_CHAIN_IDS as readonly number[]).includes(chainId)) {
    throw new OperatorError(403, `Refused: chain id ${chainId}. The operator runs only on Unichain Sepolia (1301) or Anvil (31337).`);
  }
  const chain = defineChain({
    id: chainId,
    name: chainId === 1301 ? "Unichain Sepolia" : "Anvil",
    nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
    rpcUrls: { default: { http: [url] } },
  });
  return { chain, url, client: createPublicClient({ chain, transport: http(url) }) as PublicClient };
}

function account(envName: "OPERATOR_KEEPER_KEY" | "ORACLE_SIGNER_KEY_A" | "ORACLE_SIGNER_KEY_B" | "ORACLE_SIGNER_KEY_C"): PrivateKeyAccount {
  const key = process.env[envName];
  if (!key || !/^0x[0-9a-fA-F]{64}$/.test(key)) throw new OperatorError(503, `${envName} is not set (32-byte hex with 0x).`);
  return privateKeyToAccount(key as Hex);
}

function need(name: keyof typeof CURATED_ADDRESSES): Address {
  const a = CURATED_ADDRESSES[name];
  if (a === ZERO_ADDRESS) throw new OperatorError(503, `The ${name} address is not configured (NEXT_PUBLIC_CURATED_*).`);
  return a;
}

/** A short, key-free error message. */
export function errorMessage(e: unknown): string {
  if (e instanceof OperatorError) return e.message;
  if (e instanceof BaseError) return e.shortMessage || e.name;
  return "Unexpected error";
}

async function send(
  ctx: Ctx,
  from: PrivateKeyAccount,
  call: { address: Address; abi: Abi; functionName: string; args?: readonly unknown[]; value?: bigint },
): Promise<Hex> {
  const wallet = createWalletClient({ account: from, chain: ctx.chain, transport: http(ctx.url) });
  const { request } = await ctx.client.simulateContract({ ...call, account: from } as Parameters<PublicClient["simulateContract"]>[0]);
  const hash = await wallet.writeContract(request as Parameters<typeof wallet.writeContract>[0]);
  const receipt = await ctx.client.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new OperatorError(502, `Transaction ${hash} reverted.`);
  return hash;
}

const nowS = () => BigInt(Math.floor(Date.now() / 1000));
const recentreParams = () => ({ minAmountOut: 0n, swapData: "0x" as Hex, deadline: nowS() + 60n });

function isqrt(n: bigint): bigint {
  if (n < 2n) return n;
  let x = n;
  let y = (x + 1n) / 2n;
  while (y < x) {
    x = y;
    y = (x + n / x) / 2n;
  }
  return x;
}

const Q192 = 1n << 192n;
/** USDC per ETH (1e18) ↔ pool sqrtPriceX96 (token0 ETH 18 dec, token1 USDC 6 dec): price = sqrtP² / 2^192 × 1e30. */
const priceFromSqrt = (sqrt: bigint) => (sqrt * sqrt * 10n ** 30n) / Q192;
const sqrtFromPrice = (price: bigint) => isqrt((price * Q192) / 10n ** 30n);
const sqrtAtTick = (tick: number) => BigInt(Math.floor(Math.pow(1.0001, tick / 2) * 2 ** 96));

async function slot0(ctx: Ctx) {
  const poolId = await ctx.client.readContract({ address: need("hook"), abi: curatedHookAbi, functionName: "poolId" });
  const s = await ctx.client.readContract({ address: need("stateView"), abi: stateViewAbi, functionName: "getSlot0", args: [poolId] });
  return { sqrtPriceX96: s[0], tick: s[1] };
}

async function heldSince(ctx: Ctx): Promise<bigint | null> {
  try {
    return await ctx.client.readContract({ address: need("oracle"), abi: priceOracleAbi, functionName: "heldSince" });
  } catch {
    return null; // pre-A4 oracle
  }
}

// --- Status ---------------------------------------------------------------------------------------------

export async function status() {
  const ctx = await operatorContext();
  const block = await ctx.client.getBlock();
  const state = await ctx.client.readContract({ address: need("oracle"), abi: priceOracleAbi, functionName: "read" });
  let keeper: Address | null = null;
  try {
    keeper = account("OPERATOR_KEEPER_KEY").address;
  } catch {
    keeper = null;
  }
  const signers = (["ORACLE_SIGNER_KEY_A", "ORACLE_SIGNER_KEY_B", "ORACLE_SIGNER_KEY_C"] as const).filter((k) => {
    try {
      account(k);
      return true;
    } catch {
      return false;
    }
  }).length;
  const held = await heldSince(ctx);
  return {
    enabled: true,
    chainId: ctx.chain.id,
    keeper,
    signerKeys: signers,
    blockTimestamp: block.timestamp.toString(),
    oracleTimestamp: state.timestamp.toString(),
    oracleAgeSeconds: Number(block.timestamp > state.timestamp ? block.timestamp - state.timestamp : 0n),
    heldSince: held === null ? null : held.toString(),
  };
}

// --- Keeper steps -----------------------------------------------------------------------------------------

export type PushMode = "up" | "down" | "follow" | "custom";

/** A 2-of-3 signed oracle update, exactly as PriceOracle.hashUpdate / update expect (signatures sorted by signer). */
export async function pushPrice(mode: PushMode, customBps?: number) {
  const ctx = await operatorContext();
  const oracle = need("oracle");
  const keeper = account("OPERATOR_KEEPER_KEY");
  const signers = [account("ORACLE_SIGNER_KEY_A"), account("ORACLE_SIGNER_KEY_B"), account("ORACLE_SIGNER_KEY_C")].sort((a, b) =>
    BigInt(a.address) < BigInt(b.address) ? -1 : 1,
  );
  const prev = await ctx.client.readContract({ address: oracle, abi: priceOracleAbi, functionName: "read" });
  const quorum = await ctx.client.readContract({ address: oracle, abi: priceOracleSafetyAbi, functionName: "quorum" });
  if (quorum > BigInt(signers.length)) throw new OperatorError(409, `Quorum is ${quorum}: more than the 3 signer keys.`);

  let price: bigint;
  let sqrtPriceX96: bigint;
  if (mode === "follow") {
    sqrtPriceX96 = (await slot0(ctx)).sqrtPriceX96;
    price = priceFromSqrt(sqrtPriceX96);
  } else {
    const bps = mode === "up" ? 7 : mode === "down" ? -7 : Math.trunc(customBps ?? 0);
    if (!Number.isFinite(bps) || bps === 0 || Math.abs(bps) > 5000) throw new OperatorError(400, "Custom move must be a whole number of bps, 1 to 5,000, up or down.");
    if (prev.price === 0n) throw new OperatorError(409, "The oracle has no price yet: use \"follow pool\" first.");
    price = (prev.price * BigInt(10_000 + bps)) / 10_000n;
    sqrtPriceX96 = sqrtFromPrice(price);
  }
  if (price === 0n) throw new OperatorError(409, "Computed price is zero.");

  // Anvil's clock moves only when it mines and can lag the wall clock: mine, then stamp with the chain's own time.
  const anvil = ctx.chain.id === 31337;
  if (anvil) await ctx.client.request({ method: "evm_mine" } as never);
  const block = await ctx.client.getBlock();
  let ts = anvil ? block.timestamp : nowS() - 1n;
  if (block.timestamp > ts) ts = block.timestamp;
  if (prev.timestamp + 1n > ts) ts = prev.timestamp + 1n;

  let moveBps = 5n;
  if (CURATED_ADDRESSES.trigger !== ZERO_ADDRESS) {
    try {
      moveBps = await ctx.client.readContract({ address: CURATED_ADDRESSES.trigger, abi: timeWindowTriggerAbi, functionName: "moveBps" });
    } catch {
      moveBps = 5n;
    }
  }
  const diff = price > prev.price ? price - prev.price : prev.price - price;
  const changeBps = prev.price > 0n ? (diff * 10_000n + prev.price - 1n) / prev.price : 0n;
  const lastMove =
    prev.price > 0n && changeBps > moveBps
      ? { timestamp: ts, direction: price > prev.price ? 1n : -1n, sizeBps: changeBps > 65_535n ? 65_535n : changeBps }
      : prev.lastMove;

  const u = { price, sqrtPriceX96, timestamp: ts, lastMove };
  const digest = await ctx.client.readContract({ address: oracle, abi: priceOracleSafetyAbi, functionName: "hashUpdate", args: [u] });
  const signatures = await Promise.all(signers.slice(0, Number(quorum)).map((s) => s.sign({ hash: digest })));
  const hash = await send(ctx, keeper, {
    address: oracle,
    abi: priceOracleSafetyAbi as Abi,
    functionName: "update",
    args: [u, signatures],
  });
  const held = await heldSince(ctx);
  return {
    hash,
    price: price.toString(),
    changeBps: changeBps.toString(),
    signatures: signatures.length,
    held: held !== null && held > 0n,
  };
}

export async function deployIdle() {
  const ctx = await operatorContext();
  const hash = await send(ctx, account("OPERATOR_KEEPER_KEY"), {
    address: need("strategy"),
    abi: strategyKeeperAbi as Abi,
    functionName: "deployIdle",
    args: [recentreParams()],
  });
  return { hash };
}

export async function recentre() {
  const ctx = await operatorContext();
  const strategy = need("strategy");
  const [needed, reason] = await ctx.client.readContract({ address: strategy, abi: strategyManagerAbi, functionName: "shouldRecentre" });
  if (!needed) throw new OperatorError(409, "shouldRecentre() is false: the pool is inside the range, nothing to re-centre.");
  const hash = await send(ctx, account("OPERATOR_KEEPER_KEY"), {
    address: strategy,
    abi: strategyKeeperAbi as Abi,
    functionName: "recentre",
    args: [recentreParams()],
  });
  return { hash, reason };
}

const MIN_SQRT_PRICE_PLUS_1 = 4295128740n;
const MAX_SQRT_PRICE_MINUS_1 = 1461446703485210103287273052203988822378723970341n;

/** The keeper account swaps through PoolSwapTest as the demo trader (exact input, optional price limit). */
async function traderSwap(ctx: Ctx, zeroForOne: boolean, amountIn: bigint, limit?: bigint) {
  const keeper = account("OPERATOR_KEEPER_KEY");
  const router = need("swapRouter");
  const key = await ctx.client.readContract({ address: need("strategy"), abi: strategyManagerAbi, functionName: "poolKey" });
  if (!zeroForOne) {
    const usdc = need("usdc");
    const bal = await ctx.client.readContract({ address: usdc, abi: testUsdcAbi, functionName: "balanceOf", args: [keeper.address] });
    if (bal < amountIn) await send(ctx, keeper, { address: usdc, abi: testUsdcAbi as Abi, functionName: "mint", args: [keeper.address, amountIn - bal] });
    const allowance = await ctx.client.readContract({ address: usdc, abi: testUsdcAbi, functionName: "allowance", args: [keeper.address, router] });
    if (allowance < amountIn) await send(ctx, keeper, { address: usdc, abi: testUsdcAbi as Abi, functionName: "approve", args: [router, maxUint256] });
  }
  return send(ctx, keeper, {
    address: router,
    abi: poolSwapTestAbi as Abi,
    functionName: "swap",
    args: [
      key,
      { zeroForOne, amountSpecified: -amountIn, sqrtPriceLimitX96: limit ?? (zeroForOne ? MIN_SQRT_PRICE_PLUS_1 : MAX_SQRT_PRICE_MINUS_1) },
      { takeClaims: false, settleUsingBurn: false },
      "0x",
    ],
    value: zeroForOne ? amountIn : 0n,
  });
}

export type SwapPreset = "buy2000" | "sell0.5" | "sell0.01";

export async function swapPreset(preset: SwapPreset) {
  const ctx = await operatorContext();
  const p = {
    buy2000: { zeroForOne: false, amountIn: 2_000_000_000n },
    "sell0.5": { zeroForOne: true, amountIn: 5n * 10n ** 17n },
    "sell0.01": { zeroForOne: true, amountIn: 10n ** 16n },
  }[preset];
  if (!p) throw new OperatorError(400, "Unknown swap preset.");
  return { hash: await traderSwap(ctx, p.zeroForOne, p.amountIn) };
}

/** Step 7: a large buy with the price limit one tick spacing above the range, as in the lifecycle run. */
export async function pushOutOfRange() {
  const ctx = await operatorContext();
  const pos = await ctx.client.readContract({ address: need("strategy"), abi: strategyManagerAbi, functionName: "activePosition" });
  if (pos.liquidity === 0n) throw new OperatorError(409, "No active position: deploy idle USDC first.");
  const s = await slot0(ctx);
  const limit = sqrtAtTick(pos.tickUpper + 60);
  if (s.sqrtPriceX96 >= limit) throw new OperatorError(409, "The pool is already above the range.");
  return { hash: await traderSwap(ctx, false, 1_000_000_000_000n, limit) };
}

/** Step 6: short the current gap. MockHedgeReporter.report forwards the position to RiskEngine.setHedgePosition. */
export async function reportHedge() {
  const ctx = await operatorContext();
  const reporter = need("hedgeReporter");
  const riskEngine = need("riskEngine");
  const latest = await ctx.client.readContract({ address: reporter, abi: hedgeReporterAbi, functionName: "latest" });
  const s = await slot0(ctx);
  const deltaBook = await ctx.client.readContract({ address: riskEngine, abi: riskEngineAbi, functionName: "deltaBookAt", args: [s.sqrtPriceX96] });
  const risk = await ctx.client.readContract({ address: riskEngine, abi: riskEngineAbi, functionName: "riskState" });
  const gap = deltaBook + risk.hedgePosition;
  const position = risk.hedgePosition - gap;
  const block = await ctx.client.getBlock();
  const first = latest.nonce === 0n;
  const report = {
    position,
    equityUsdc: first ? 500_000_000n : latest.equityUsdc,
    marginBalanceUsdc: first ? 500_000_000n : latest.marginBalanceUsdc,
    fundingPaidUsdc: latest.fundingPaidUsdc,
    cumulativeDepositsUsdc: first ? 500_000_000n : latest.cumulativeDepositsUsdc,
    cumulativeWithdrawalsUsdc: latest.cumulativeWithdrawalsUsdc,
    timestamp: block.timestamp > latest.timestamp ? block.timestamp : latest.timestamp,
    nonce: latest.nonce + 1n,
  };
  const hash = await send(ctx, account("OPERATOR_KEEPER_KEY"), {
    address: reporter,
    abi: hedgeReporterAbi as Abi,
    functionName: "report",
    args: [report, "0x"],
  });
  return { hash, position: position.toString(), gap: gap.toString(), nonce: report.nonce.toString() };
}
