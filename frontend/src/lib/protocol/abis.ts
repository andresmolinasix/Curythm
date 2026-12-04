import { erc20Abi } from "viem";

// --- ReservePool --------------------------------------------------------------

export const reservePoolAbi = [
  {
    type: "function",
    name: "getReserveState",
    stateMutability: "view",
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [
      {
        name: "",
        type: "tuple",
        components: [
          { name: "totalReserve", type: "uint256" },
          { name: "pendingLiabilities", type: "uint256" },
          { name: "alphaRate", type: "uint256" },
          { name: "lambdaRate", type: "uint256" },
          { name: "thetaMin", type: "uint256" },
          { name: "thetaFull", type: "uint256" },
        ],
      },
    ],
  },
  {
    type: "function",
    name: "regimeOf",
    stateMutability: "view",
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [{ name: "", type: "uint8" }],
  },
  {
    type: "function",
    name: "liabilityOf",
    stateMutability: "view",
    inputs: [{ name: "positionId", type: "bytes32" }],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "getPremiumParams",
    stateMutability: "view",
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [
      {
        name: "",
        type: "tuple",
        components: [
          { name: "kappa", type: "uint256" },
          { name: "rho", type: "uint256" },
          { name: "alphaMax", type: "uint256" },
        ],
      },
    ],
  },
  {
    type: "event",
    name: "PremiumDeposited",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "amount", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "ClaimPaid",
    inputs: [
      { name: "positionId", type: "bytes32", indexed: true },
      { name: "to", type: "address", indexed: true },
      { name: "amount", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "AlphaRateUpdated",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "newAlphaRate", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "LambdaRateUpdated",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "newLambdaRate", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "ThetaUpdated",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "thetaMin", type: "uint256", indexed: false },
      { name: "thetaFull", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "PremiumParamsUpdated",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "kappa", type: "uint256", indexed: false },
      { name: "rho", type: "uint256", indexed: false },
      { name: "alphaMax", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "LiabilityRecorded",
    inputs: [
      { name: "positionId", type: "bytes32", indexed: true },
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "residual", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "EpochSettled",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "totalPaid", type: "uint256", indexed: false },
      { name: "remainingLiabilities", type: "uint256", indexed: false },
      { name: "reserveBalance", type: "uint256", indexed: false },
    ],
  },
] as const;

// --- Coverage hook -------------------------------------------------------------

export const coverageHookAbi = [
  {
    type: "function",
    name: "positionOf",
    stateMutability: "view",
    inputs: [{ name: "positionId", type: "bytes32" }],
    outputs: [
      {
        name: "",
        type: "tuple",
        components: [
          { name: "poolId", type: "bytes32" },
          { name: "registrant", type: "address" },
          { name: "salt", type: "bytes32" },
          { name: "liquidity", type: "uint128" },
          { name: "tickLower", type: "int24" },
          { name: "tickUpper", type: "int24" },
          { name: "sqrtPriceX96Open", type: "uint160" },
          { name: "open", type: "bool" },
          { name: "coverageNotional", type: "uint256" },
          { name: "openTs", type: "uint64" },
          { name: "paidThroughTs", type: "uint64" },
          { name: "lastOwner", type: "address" },
          { name: "coverageState", type: "uint8" },
        ],
      },
    ],
  },
  {
    type: "function",
    name: "quoteDivergence",
    stateMutability: "view",
    inputs: [{ name: "positionId", type: "bytes32" }],
    outputs: [
      { name: "divergence", type: "uint256" },
      { name: "downside", type: "bool" },
    ],
  },
  {
    type: "function",
    name: "renewCoverage",
    stateMutability: "nonpayable",
    inputs: [{ name: "positionId", type: "bytes32" }],
    outputs: [],
  },
  {
    type: "function",
    name: "pokeDivergence",
    stateMutability: "nonpayable",
    inputs: [{ name: "positionId", type: "bytes32" }],
    outputs: [],
  },
  {
    type: "event",
    name: "PositionOpened",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "positionId", type: "bytes32", indexed: true },
      { name: "registrant", type: "address", indexed: false },
      { name: "salt", type: "bytes32", indexed: false },
      { name: "tickLower", type: "int24", indexed: false },
      { name: "tickUpper", type: "int24", indexed: false },
      { name: "liquidity", type: "uint128", indexed: false },
      { name: "sqrtPriceX96Open", type: "uint160", indexed: false },
    ],
  },
  {
    type: "event",
    name: "PositionClosed",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "positionId", type: "bytes32", indexed: true },
      { name: "sqrtPriceX96Close", type: "uint160", indexed: false },
    ],
  },
  {
    type: "event",
    name: "PremiumAccrued",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "amount", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "CoverageStateChanged",
    inputs: [
      { name: "positionId", type: "bytes32", indexed: true },
      { name: "state", type: "uint8", indexed: false },
    ],
  },
  {
    type: "event",
    name: "ILUpdated",
    inputs: [
      { name: "poolId", type: "bytes32", indexed: true },
      { name: "positionId", type: "bytes32", indexed: true },
      { name: "divergence", type: "uint256", indexed: false },
      { name: "downside", type: "bool", indexed: false },
    ],
  },
] as const;

// --- MockUSDC (ERC20 + permissionless faucet mint) -----------------------------

export const mockUsdcAbi = [
  ...erc20Abi,
  {
    type: "function",
    name: "mint",
    stateMutability: "nonpayable",
    inputs: [
      { name: "to", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [],
  },
] as const;

// --- Uniswap v4 StateView lens (read-only PoolManager state) ------------------

export const stateViewAbi = [
  {
    type: "function",
    name: "getSlot0",
    stateMutability: "view",
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [
      { name: "sqrtPriceX96", type: "uint160" },
      { name: "tick", type: "int24" },
      { name: "protocolFee", type: "uint24" },
      { name: "lpFee", type: "uint24" },
    ],
  },
  {
    type: "function",
    name: "getLiquidity",
    stateMutability: "view",
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [{ name: "liquidity", type: "uint128" }],
  },
  {
    type: "function",
    name: "getTickBitmap",
    stateMutability: "view",
    inputs: [
      { name: "poolId", type: "bytes32" },
      { name: "tick", type: "int16" },
    ],
    outputs: [{ name: "tickBitmap", type: "uint256" }],
  },
  {
    type: "function",
    name: "getTickLiquidity",
    stateMutability: "view",
    inputs: [
      { name: "poolId", type: "bytes32" },
      { name: "tick", type: "int24" },
    ],
    outputs: [
      { name: "liquidityGross", type: "uint128" },
      { name: "liquidityNet", type: "int128" },
    ],
  },
] as const;

// --- Uniswap v4 PoolManager (Swap events only) ------------------------------

export const poolManagerAbi = [
  {
    type: "event",
    name: "Swap",
    inputs: [
      { name: "id", type: "bytes32", indexed: true },
      { name: "sender", type: "address", indexed: true },
      { name: "amount0", type: "int128", indexed: false },
      { name: "amount1", type: "int128", indexed: false },
      { name: "sqrtPriceX96", type: "uint160", indexed: false },
      { name: "liquidity", type: "uint128", indexed: false },
      { name: "tick", type: "int24", indexed: false },
      { name: "fee", type: "uint24", indexed: false },
    ],
  },
] as const;

// --- Uniswap v4 PositionManager (mint via modifyLiquidities) -------------------

export const v4PositionManagerAbi = [
  {
    type: "function",
    name: "modifyLiquidities",
    stateMutability: "payable",
    inputs: [
      { name: "unlockData", type: "bytes" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [],
  },
  {
    type: "event",
    name: "Transfer",
    inputs: [
      { name: "from", type: "address", indexed: true },
      { name: "to", type: "address", indexed: true },
      { name: "tokenId", type: "uint256", indexed: true },
    ],
  },
] as const;

// --- Permit2 (IAllowanceTransfer) ----------------------------------------------

export const permit2Abi = [
  {
    type: "function",
    name: "approve",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "spender", type: "address" },
      { name: "amount", type: "uint160" },
      { name: "expiration", type: "uint48" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "allowance",
    stateMutability: "view",
    inputs: [
      { name: "owner", type: "address" },
      { name: "token", type: "address" },
      { name: "spender", type: "address" },
    ],
    outputs: [
      { name: "amount", type: "uint160" },
      { name: "expiration", type: "uint48" },
      { name: "nonce", type: "uint48" },
    ],
  },
] as const;

// --- Uniswap v4 swap router (hookmate IUniswapV4Router04, single-pool variant) --

export const v4RouterAbi = [
  {
    type: "function",
    name: "swapExactTokensForTokens",
    stateMutability: "payable",
    inputs: [
      { name: "amountIn", type: "uint256" },
      { name: "amountOutMin", type: "uint256" },
      { name: "zeroForOne", type: "bool" },
      {
        name: "poolKey",
        type: "tuple",
        components: [
          { name: "currency0", type: "address" },
          { name: "currency1", type: "address" },
          { name: "fee", type: "uint24" },
          { name: "tickSpacing", type: "int24" },
          { name: "hooks", type: "address" },
        ],
      },
      { name: "hookData", type: "bytes" },
      { name: "receiver", type: "address" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ name: "", type: "int256" }],
  },
] as const;
