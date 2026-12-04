import { encodeAbiParameters, keccak256, toHex, type Address, type Hex } from "viem";

// --- Deployed contracts (Unichain Sepolia, chainId 1301) --------------------

export const RESERVE_POOL_ADDRESS: Address = "0x48Afd59522212128a4b8D65C856631Ba28A13546";
export const COVERAGE_HOOK_ADDRESS: Address = "0x7B04df6670dA2350fFF226D5dC4D6e4459E10540";
export const MOCK_USDC_ADDRESS: Address = "0xF1B1b76CE7E689E9AFB9b7Ad5Ff770BA17C949b8";
export const V4_SWAP_ROUTER_ADDRESS: Address = "0x9cD2b0a732dd5e023a5539921e0FD1c30E198Dba";
export const V4_POSITION_MANAGER_ADDRESS: Address = "0xf969Aee60879C54bAAed9F3eD26147Db216Fd664";
export const POOL_MANAGER_ADDRESS: Address = "0x00B036B58a818B1BC34d502D3fE730Db729e62AC";
export const STATE_VIEW_ADDRESS: Address = "0xc199F1072a74D4e905ABa1A84d9a45E2546B6222";
export const PERMIT2_ADDRESS: Address = "0x000000000022D473030F116dDEE9F6B43aC78BA3";

export const NATIVE_ETH_ADDRESS: Address = "0x0000000000000000000000000000000000000000";

// --- Primary pool (native ETH / MockUSDC, coverage hook) ---------------------

export const PRIMARY_POOL_ID: Hex =
  "0x2e2bbfe545680069099428f1edf982d20282baabac3eabf71024d75d743129be";

export const PRIMARY_POOL_KEY = {
  currency0: NATIVE_ETH_ADDRESS,
  currency1: MOCK_USDC_ADDRESS,
  fee: 3000,
  tickSpacing: 60,
  hooks: COVERAGE_HOOK_ADDRESS,
} as const;

// --- New-position tick range (matches LP Position #7752's wide range) ---------

export const NEW_POSITION_TICK_LOWER = -60000;
export const NEW_POSITION_TICK_UPPER = 60000;

// --- Known LP positions (Phase B will append more here) ----------------------

export interface KnownPosition {
  tokenId: bigint;
  tickLower: number;
  tickUpper: number;
  label: string;
}

export const KNOWN_POSITIONS: KnownPosition[] = [
  { tokenId: 7752n, tickLower: -60000, tickUpper: 60000, label: "LP Position #7752" },
];

/// positionId = keccak256(abi.encode(poolId, tickLower, tickUpper, bytes32(tokenId)))
export function computePositionId(tickLower: number, tickUpper: number, tokenId: bigint): Hex {
  const salt = toHex(tokenId, { size: 32 });

  return keccak256(
    encodeAbiParameters(
      [
        { type: "bytes32" },
        { type: "int24" },
        { type: "int24" },
        { type: "bytes32" },
      ],
      [PRIMARY_POOL_ID, tickLower, tickUpper, salt],
    ),
  );
}
