# Curythm

Dark frontend to open ETH / USDC Uniswap v4 liquidity positions with
impermanent-loss coverage on Unichain Sepolia, and to follow them live.
It uses the coverage contracts (hook, reserve, MockUSDC) already deployed.

```bash
npm install
cp .env.example .env.local   # optional: custom RPC
npm run dev                  # http://localhost:3000
```

## Pages

| Route        | What it does |
| ------------ | ------------ |
| `/`          | Pool price, coverage reserve status, your positions, protocol activity |
| `/open`      | Test USDC faucet → approve USDC → approve in Permit2 → open the position (with or without coverage) |
| `/positions` | Each position's coverage, impermanent loss, amount owed, renew coverage / update IL; track a position by token ID |

## Where things live

- `src/config/brand.ts`: **product name**. Change it here and it updates everywhere.
- `src/app/globals.css`: colour tokens for the dark theme.
- `src/lib/protocol/`: addresses, ABIs, chain, liquidity math.
- `src/lib/wagmi.ts`: wallet setup (browser wallets via EIP-6963 + MetaMask SDK).
