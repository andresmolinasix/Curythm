# Curythm frontend

The Curythm website. One Next.js app holds both:

- **The presentation.** The landing page at `/` tells the story (the problem, the
  solution, how it works and live proof that it runs) before anyone opens the app.
  It replaces a separate slide deck: the pitch lives on the site.
- **The full position lifecycle.** The app lets a liquidity provider open an
  ETH / USDC Uniswap v4 position with impermanent-loss coverage on Unichain Sepolia
  and follow it from the first deposit to the coverage it earns. Everything is read
  live from the coverage contracts (hook, reserve, MockUSDC) already deployed there.

## Getting started

Requires Node.js 20.9 or newer. Run these commands from this `frontend/` folder.

```bash
npm install                  # install dependencies
cp .env.example .env.local   # optional: custom RPC
npm run dev                  # start the dev server at http://localhost:3000
```

For a production build: `npm run build && npm start`.

## The lifecycle, page by page

| Step | Route | What happens |
| ---- | ----- | ------------ |
| 0. Understand | `/` | Landing page and presentation: why impermanent loss hurts LPs, what Curythm does about it, how the hook and the reserve work together. "Launch app" leads to `/app`. |
| 1. Look around | `/app` | Overview: live pool price, the reserve that backs coverage, the live option, your positions and protocol activity. |
| 2. Get ready | `/open` | Test USDC faucet, approve USDC, approve in Permit2. |
| 3. Open | `/open` | Deposit ETH and USDC across a wide range, with coverage on (your wallet pays the premium) or off (coverage starts suspended). |
| 4. Follow | `/positions` | Each position's coverage state, impermanent loss now and what the reserve owes you. Positions opened elsewhere can be tracked by token ID. |
| 5. Maintain | `/positions` | Renew coverage (pay the next premium and return to Active) or record the current impermanent loss on-chain. |
| Live market | `/option` | The option sized to the liquidity at today's price, and how each trade resizes it. |

The landing page sits in the `(site)` route group; the app pages share the
sidebar, ticker and command palette (Ctrl/Cmd + K) from the `(app)` route group.

## Where things live

- `src/config/brand.ts`: **product name**. Change it here and it updates everywhere.
- `src/components/brand-mark.tsx` and `src/app/icon.svg`: logo mark (price waveform through a coverage band).
- `src/app/globals.css`: colour tokens for the dark theme (violet night, lilac for coverage, apricot for the live price).
- `src/app/(site)/` and `src/components/landing/`: the landing page and presentation.
- `src/app/(app)/` and `src/components/app-shell.tsx`: the app pages and their shell.
- `src/lib/protocol/`: addresses, ABIs, chain, liquidity math, live option and market depth.
- `src/lib/wagmi.ts`: wallet setup (MetaMask browser extension only; contract reads go through the public RPC).
