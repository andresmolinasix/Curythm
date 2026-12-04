/**
 * Minimal viem ABIs for the Curated Liquidity Hook contracts, hand-written from
 * the frozen interfaces in `src/interfaces/` (ICuratedVault, IStrategyManager,
 * ICuratedHook, IPriceOracle, CuratedTypes). Only the functions and events the
 * curated screens use are listed; names, types and tuple layouts match the .sol
 * files exactly.
 */

// --- Shared tuples (CuratedTypes.sol) -------------------------------------------

const navBreakdown = {
  name: "",
  type: "tuple",
  internalType: "struct NavBreakdown",
  components: [
    { name: "positionValue", type: "uint256" },
    { name: "idleUsdc", type: "uint256" },
    { name: "idleEthValue", type: "uint256" },
    { name: "hedgeEquity", type: "int256" },
    { name: "marginInTransit", type: "uint256" },
    { name: "accruedCosts", type: "uint256" },
    { name: "total", type: "uint256" },
  ],
} as const;

const position = {
  name: "",
  type: "tuple",
  internalType: "struct Position",
  components: [
    { name: "tickLower", type: "int24" },
    { name: "tickUpper", type: "int24" },
    { name: "liquidity", type: "uint128" },
    { name: "salt", type: "bytes32" },
  ],
} as const;

const rangeConfig = {
  name: "",
  type: "tuple",
  internalType: "struct RangeConfig",
  components: [
    { name: "widthBelowBps", type: "uint256" },
    { name: "widthAboveBps", type: "uint256" },
    { name: "edgeBufferBps", type: "uint256" },
    { name: "edgeDwell", type: "uint256" },
    { name: "method", type: "uint8" },
    { name: "maxSlippageBps", type: "uint256" },
    { name: "maxPoolOracleDeviationBps", type: "uint256" },
  ],
} as const;

const poolKey = {
  name: "",
  type: "tuple",
  internalType: "struct PoolKey",
  components: [
    { name: "currency0", type: "address" },
    { name: "currency1", type: "address" },
    { name: "fee", type: "uint24" },
    { name: "tickSpacing", type: "int24" },
    { name: "hooks", type: "address" },
  ],
} as const;

const oracleState = {
  name: "state",
  type: "tuple",
  internalType: "struct OracleState",
  components: [
    { name: "price", type: "uint256" },
    { name: "sqrtPriceX96", type: "uint256" },
    { name: "timestamp", type: "uint256" },
    {
      name: "lastMove",
      type: "tuple",
      internalType: "struct LastMove",
      components: [
        { name: "timestamp", type: "uint256" },
        { name: "direction", type: "int256" },
        { name: "sizeBps", type: "uint256" },
      ],
    },
  ],
} as const;

const view = "view" as const;
const nonpayable = "nonpayable" as const;
const u256 = (name = "") => ({ name, type: "uint256" }) as const;
const addr = (name = "") => ({ name, type: "address" }) as const;

// --- ICuratedVault (ERC-4626 + queue views) --------------------------------------

export const curatedVaultAbi = [
  { type: "function", name: "asset", stateMutability: view, inputs: [], outputs: [addr()] },
  { type: "function", name: "totalAssets", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "totalSupply", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "balanceOf", stateMutability: view, inputs: [addr("account")], outputs: [u256()] },
  { type: "function", name: "previewDeposit", stateMutability: view, inputs: [u256("assets")], outputs: [u256()] },
  { type: "function", name: "previewRedeem", stateMutability: view, inputs: [u256("shares")], outputs: [u256()] },
  { type: "function", name: "maxDeposit", stateMutability: view, inputs: [addr("receiver")], outputs: [u256()] },
  { type: "function", name: "maxWithdraw", stateMutability: view, inputs: [addr("owner")], outputs: [u256()] },
  { type: "function", name: "maxRedeem", stateMutability: view, inputs: [addr("owner")], outputs: [u256()] },
  { type: "function", name: "depositCap", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "bufferTargetBps", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "depositsPaused", stateMutability: view, inputs: [], outputs: [{ name: "", type: "bool" }] },
  { type: "function", name: "strategy", stateMutability: view, inputs: [], outputs: [addr()] },
  {
    type: "function",
    name: "deposit",
    stateMutability: nonpayable,
    inputs: [u256("assets"), addr("receiver")],
    outputs: [u256("shares")],
  },
  {
    type: "function",
    name: "redeem",
    stateMutability: nonpayable,
    inputs: [u256("shares"), addr("receiver"), addr("owner")],
    outputs: [u256("assets")],
  },
  {
    type: "event",
    name: "Deposit",
    inputs: [
      { name: "sender", type: "address", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "assets", type: "uint256", indexed: false },
      { name: "shares", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "Withdraw",
    inputs: [
      { name: "sender", type: "address", indexed: true },
      { name: "receiver", type: "address", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "assets", type: "uint256", indexed: false },
      { name: "shares", type: "uint256", indexed: false },
    ],
  },
] as const;

// --- IStrategyManager -------------------------------------------------------------

export const strategyManagerAbi = [
  { type: "function", name: "nav", stateMutability: view, inputs: [], outputs: [navBreakdown] },
  { type: "function", name: "totalNav", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "activePosition", stateMutability: view, inputs: [], outputs: [position] },
  { type: "function", name: "rangeConfig", stateMutability: view, inputs: [], outputs: [rangeConfig] },
  { type: "function", name: "poolKey", stateMutability: view, inputs: [], outputs: [poolKey] },
  { type: "function", name: "idleUsdc", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "idleEth", stateMutability: view, inputs: [], outputs: [u256()] },
  { type: "function", name: "isPulled", stateMutability: view, inputs: [], outputs: [{ name: "", type: "bool" }] },
  {
    type: "function",
    name: "shouldRecentre",
    stateMutability: view,
    inputs: [],
    outputs: [
      { name: "needed", type: "bool" },
      { name: "reason", type: "uint8" },
    ],
  },
  {
    type: "function",
    name: "targetRange",
    stateMutability: view,
    inputs: [],
    outputs: [
      { name: "tickLower", type: "int24" },
      { name: "tickUpper", type: "int24" },
    ],
  },
  {
    type: "event",
    name: "Recentred",
    inputs: [
      { name: "oldTickLower", type: "int24", indexed: false },
      { name: "oldTickUpper", type: "int24", indexed: false },
      { name: "newTickLower", type: "int24", indexed: false },
      { name: "newTickUpper", type: "int24", indexed: false },
      { name: "liquidity", type: "uint128", indexed: false },
      { name: "method", type: "uint8", indexed: false },
      { name: "swapAmountIn", type: "uint256", indexed: false },
      { name: "swapAmountOut", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "IdleDeployed",
    inputs: [
      { name: "usdcIn", type: "uint256", indexed: false },
      { name: "ethBought", type: "uint256", indexed: false },
      { name: "liquidityAdded", type: "uint128", indexed: false },
    ],
  },
  {
    type: "event",
    name: "DepositReceived",
    inputs: [{ name: "assets", type: "uint256", indexed: false }],
  },
  {
    type: "event",
    name: "WithdrawalPaid",
    inputs: [
      { name: "to", type: "address", indexed: true },
      { name: "assets", type: "uint256", indexed: false },
    ],
  },
] as const;

// --- ICuratedHook -------------------------------------------------------------------

export const curatedHookAbi = [
  {
    type: "function",
    name: "quoteFee",
    stateMutability: view,
    inputs: [
      { name: "zeroForOne", type: "bool" },
      { name: "amountSpecified", type: "int256" },
    ],
    outputs: [
      { name: "feePips", type: "uint24" },
      { name: "multiplierWad", type: "uint256" },
      { name: "reason", type: "uint8" },
    ],
  },
  { type: "function", name: "poolId", stateMutability: view, inputs: [], outputs: [{ name: "", type: "bytes32" }] },
  { type: "function", name: "surchargePaused", stateMutability: view, inputs: [], outputs: [{ name: "", type: "bool" }] },
  {
    type: "event",
    name: "SwapClassified",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "zeroForOne", type: "bool", indexed: false },
      { name: "amount0", type: "int128", indexed: false },
      { name: "amount1", type: "int128", indexed: false },
      { name: "feePips", type: "uint24", indexed: false },
      { name: "multiplierWad", type: "uint256", indexed: false },
      { name: "flagged", type: "bool", indexed: false },
      { name: "oracleAge", type: "uint256", indexed: false },
      { name: "reason", type: "uint8", indexed: false },
    ],
  },
  {
    type: "event",
    name: "OutOfRange",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "tick", type: "int24", indexed: false },
      { name: "tickLower", type: "int24", indexed: false },
      { name: "tickUpper", type: "int24", indexed: false },
    ],
  },
] as const;

// --- IPriceOracle ---------------------------------------------------------------------

export const priceOracleAbi = [
  { type: "function", name: "read", stateMutability: view, inputs: [], outputs: [oracleState] },
  {
    type: "function",
    name: "isStale",
    stateMutability: view,
    inputs: [u256("maxAge")],
    outputs: [{ name: "", type: "bool" }],
  },
] as const;

// --- Uniswap v4 periphery: StateView (pool price) and PoolSwapTest (swaps) ------------

export const stateViewAbi = [
  {
    type: "function",
    name: "getSlot0",
    stateMutability: view,
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [
      { name: "sqrtPriceX96", type: "uint160" },
      { name: "tick", type: "int24" },
      { name: "protocolFee", type: "uint24" },
      { name: "lpFee", type: "uint24" },
    ],
  },
] as const;

/** v4-core `PoolSwapTest.swap`: the router the lifecycle demo swaps through. */
export const poolSwapTestAbi = [
  {
    type: "function",
    name: "swap",
    stateMutability: "payable",
    inputs: [
      { ...poolKey, name: "key" },
      {
        name: "params",
        type: "tuple",
        internalType: "struct SwapParams",
        components: [
          { name: "zeroForOne", type: "bool" },
          { name: "amountSpecified", type: "int256" },
          { name: "sqrtPriceLimitX96", type: "uint160" },
        ],
      },
      {
        name: "testSettings",
        type: "tuple",
        internalType: "struct PoolSwapTest.TestSettings",
        components: [
          { name: "takeClaims", type: "bool" },
          { name: "settleUsingBurn", type: "bool" },
        ],
      },
      { name: "hookData", type: "bytes" },
    ],
    outputs: [{ name: "delta", type: "int256" }],
  },
] as const;

/** Test USDC: ERC-20 reads and approve, plus the open `mint` of the demo's mock token (faucet). */
export const testUsdcAbi = [
  { type: "function", name: "balanceOf", stateMutability: view, inputs: [addr("account")], outputs: [u256()] },
  {
    type: "function",
    name: "allowance",
    stateMutability: view,
    inputs: [addr("owner"), addr("spender")],
    outputs: [u256()],
  },
  {
    type: "function",
    name: "approve",
    stateMutability: nonpayable,
    inputs: [addr("spender"), u256("amount")],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "mint",
    stateMutability: nonpayable,
    inputs: [addr("to"), u256("amount")],
    outputs: [],
  },
] as const;
