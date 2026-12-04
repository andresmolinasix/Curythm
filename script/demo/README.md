# Curythm demo: replicate it on your machine

**Keep the fees. Price the stale quote.**

## The problem

Liquidity providers on ETH/USDC lose money to stale quotes. We compared about two years of 1-second CEX prices with
every swap in the 0.05% and 0.30% ETH/USDC pools on Base and Unichain (about 126 million price ticks and 7 million
swaps):

- **Passive LPs lose in both fee tiers:** $9–$11 per $10k of in-range liquidity per day, roughly 35–40% a year.
- **The loss is adverse selection.** In the 0.05% pool, realised LVR is 0.91× the theoretical bound: the fee deters
  almost none of the arbitrage.
- **It arrives on volatile days, within seconds.** Most of the loss comes from trades executed within a second of a
  CEX move; calm days are roughly break-even.
- **Raising the static fee doesn't help.** Capital moves between tiers until both earn the same; the static fee is an
  equilibrium, not a lever.
- **The loss comes from stale prices, not identifiable bad actors.** It is spread across many senders, including
  routed retail flow. The defence is to price the mispricing, not to blacklist traders.
- **The gap is closable with a modest surcharge.** If arbitrage-like trades alone paid about 1.32× the base fee, the
  pool would break even at unchanged volume.

## What Curythm does

One pool, one hook, three keepers, on Uniswap v4:

- **A dynamic-fee hook** prices every swap against a 2-of-3 signed, USDC-denominated oracle. A swap that chases a
  fresh price move (within 12 seconds) pays a surcharge, 0.60%; everything else pays the base fee, 0.30%. Ordinary
  users are never penalised for trading against the move.
- **A vault** (ERC-4626, USDC in, shares out) is the pool's only liquidity provider. Shares are priced at NAV, valued
  at the oracle price, never the pool price.
- **A strategy** keeps the vault's capital in one concentrated range around the oracle price and re-centres it when
  the market leaves the range.
- **A risk engine** tracks the book's ETH exposure and raises a hedge intent when it leaves its band; a hedge keeper
  shorts ETH perps.
- **Safety guards** pause deposits and redemptions automatically when the oracle is stale or the pool drifts too far
  from it. No role can block withdrawals, and an emergency exit mode can pull all liquidity.

## This demo

This runs the whole Curated Liquidity stack on a local Anvil fork of Unichain Sepolia: the hook, the signed oracle,
the vault, the strategy, the risk engine and a hedge reporter. It also runs the web app and a volatility scenario you
start from the browser. Everything is local and uses throwaway keys and test tokens; nothing is sent to a real network.

Time: about 20 minutes the first time (installs), then about 3 minutes per fresh start.

## 1. What you need

| Tool | Version used | Install |
|---|---|---|
| Git | any recent | https://git-scm.com |
| Foundry (forge, anvil, cast) | **v1.10.1** | `curl -L https://foundry.paradigm.xyz \| bash`, then `foundryup -i v1.10.1` |
| Python | 3.11 | with `pip install "web3==7.16.*"` (installs eth-account too) |
| Node.js | 22 | https://nodejs.org (npm included) |
| Internet | | Anvil forks the public RPC `https://sepolia.unichain.org` |

On **Windows** run every command in **Git Bash**, not PowerShell. The one-command start (`pitch_reset.sh`) is
Windows-only. On macOS or Linux, use the manual start in step 4b.

The scripts call `python`. If your system only has `python3` (common on macOS), make `python` available first, for
example with a virtual environment: `python3 -m venv .venv && source .venv/bin/activate && pip install "web3==7.16.*"`.

You don't need MetaMask: the app has a built-in local test wallet.

## 2. Get the code (two branches, side by side)

The demo scripts live on `demo/deploy`; the web app lives on `frontend/merge-5a118bb`. The scripts expect the app in a
sibling folder called `UHI-11-fe`.

```bash
cd ~/Desktop
git clone https://github.com/andresmolinasix/Curythm.git UHI-11-demo
cd UHI-11-demo
git switch demo/deploy
git worktree add ../UHI-11-fe frontend/merge-5a118bb
```

Result:

```
Desktop/
  UHI-11-demo/   contracts + demo scripts (branch demo/deploy)
  UHI-11-fe/     web app in UHI-11-fe/frontend (branch frontend/merge-5a118bb)
```

## 3. Install once

```bash
cd ~/Desktop/UHI-11-demo
forge soldeer install          # Solidity dependencies
forge build                    # first build takes a few minutes

cd ~/Desktop/UHI-11-fe/frontend
npm install
```

## 4a. Start everything (Windows, one command)

```bash
cd ~/Desktop/UHI-11-demo
bash script/demo/pitch_reset.sh
```

It takes about 3 minutes and prints `5/5 price keep-alive on` and `Ready` at the end. In order, it:
1. Stops anything on ports 8545 and 3000.
2. Starts a fresh Anvil fork (chain id 31337) in a minimised window.
3. Deploys and seeds the stack: first signed price, a 1,000 USDC deposit, liquidity deployed, a 10% redeem.
4. Creates the local test wallet (100 ETH, 10,000 test USDC) and writes `UHI-11-fe/frontend/.env.local`.
5. Starts the web app in a second minimised window.
6. Turns on the price keep-alive.

Close the two minimised windows to stop. Run the same command again for a clean start.

## 4b. Start everything (macOS / Linux, or by hand)

Terminal 1:
```bash
anvil --fork-url https://sepolia.unichain.org --chain-id 31337
```

Terminal 2:
```bash
cd ~/Desktop/UHI-11-demo
bash script/demo/anvil_lifecycle.sh ../UHI-11-fe/frontend
cd ../UHI-11-fe/frontend && npm run dev
```

Then open http://localhost:3000/strategy and tick **Keep the oracle price fresh between runs** in the Scenario panel.

## 5. Run the demo

Open http://localhost:3000 in your browser.

1. **Landing page:** step through the story with the button at the bottom right, or the ← → keys.
2. **Connect:** click **Use local test wallet** at the top right; the address starts with `0x`.
3. **Vault** (`/vault`): type 1000, click **Let the vault move your USDC**, then **Deposit and receive shares**.
4. **Strategy** (`/strategy`): in the **Volatility scenario** panel, set **Pace** to **Slow** and click
   **Run the full story**. Or click one phase in the tracker to run just that phase.

| Phase | What happens | Where to look |
|---|---|---|
| 1 · Calm | Small moves; ordinary swaps pay 0.30% | Event feed, "Fee now" in the top bar |
| 2 · Shock | ETH +1.5% in 3 signed steps; arbitrage chasing the move is flagged and pays 0.60%; a hedge intent is raised and the hedge keeper answers | Feed (purple FLAGGED lines, `risk`, `hedge`), counters |
| 3 · Trend | Price leaves the range; the keeper re-centres it | **Active range** chart below the panel |
| 4 · Stall | Price pushes stop: alert at 330 s, stale at 360 s; NAV shows "Paused" and a deposit is refused | NAV, range status, feed |
| 5 · Recovery | A fresh signed price; deposits and redeems work again | NAV, Vault activity |

On Anvil the runner skips time forward, so the whole story takes about a minute (Slow pace: a bit more). Each run
continues from the last price, so ETH keeps rising across runs. Start clean with step 4 again.

The screens **Fees and toxic flow**, **Hedge** and **Oracle and safety** still show built-in sample data, not this
chain. Use Strategy, Vault and the top bar for the live run.

Without the web app, the same story runs in a terminal:
```bash
cd ~/Desktop/UHI-11-demo
PYTHONIOENCODING=utf-8 python script/demo/scenario.py --env script/demo/.out/env.sh --pace 1.5
```

## 6. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| NAV shows "Paused", buttons say "Paused by the price safety guard" outside the Stall phase | No signed price for more than 6 minutes | On /strategy untick and re-tick **Keep the oracle price fresh**: it pushes a price at once |
| `No such file or directory: script/demo/...` | Command run from the wrong folder | `cd ~/Desktop/UHI-11-demo` first |
| `EADDRINUSE` / port 3000 or 8545 in use | An old Anvil or app is still running | Close it, or re-run `pitch_reset.sh` (Windows), which stops both |
| Pages show old numbers or errors after a restart | The tab still points at the previous chain | Reload the tab and click **Use local test wallet** again |
| Scenario panel doesn't appear on /strategy | `.env.local` missing `OPERATOR_ENABLED=1` / `SCENARIO_DEMO_DIR` | Re-run step 4 (it rewrites `.env.local`), then restart `npm run dev` |
| `deploy failed` in step 4 | The public RPC was unreachable or slow | Check internet, then run step 4 again |

## What is real and what is simulated

| Real (the contracts as reviewed on `main`, or their demo versions) | Simulated for the demo |
|---|---|
| Uniswap v4 PoolManager on the Unichain Sepolia fork; the CuratedHook and its 0.30% / 0.60% fees; the 2-of-3 signed oracle with its change bound; the vault, the strategy, the re-centre, the risk engine, the NAV safety guard | ETH price moves (pushed by the script, not a market feed); the perp hedge (`MockHedgeReporter`: the keeper reports a short, no perp venue); the external swap venue (`DemoSwapAdapter`, priced at the oracle); USDC (a test token anyone can mint); the oracle's holding rule (`DemoPriceOracle`, until task A4) |

Keys: the deploy creates fresh random keys for the admin, keeper and oracle signers on every start. They exist only on
your local fork and are written only to git-ignored files (`script/demo/.out/`, `frontend/.env.local`).

## Status (2026-12-04)

**On `main`, reviewed and merged.** Each piece passes the full local gate: tests, fuzz and invariant tests,
differential checks against an independent Python model, Slither, and coverage.
- The CuratedHook with the 0.30% / 0.60% dynamic fee and the 12-second toxic-flow trigger.
- The 2-of-3 signed PriceOracle with its change bound.
- The RiskEngine and the Guardian with its timelock.
- The StrategyManager with NAV at the oracle price, its safety guards, and the re-centre (merged today, including a
  fix for a vault double-count that a malicious swap venue could have triggered).

**Built, in review.** Fallback pull/restore and the emergency exit mode (task E4). Withdrawals stay open while the
liquidity is pulled.

**Demo-only for now.** The holding rule of the oracle (stand-in contract), the perp hedge (simulated reporter), the
external swap venue (priced at the oracle) and the test USDC. See "What is real and what is simulated" above.

**Next.**
1. The production vault and its deposit deployment.
2. Hedge accounting against a real perp venue.
3. The oracle holding rule.
4. A public deployment on Unichain Sepolia (scripted, not yet broadcast).
5. Live data on the Fees, Hedge and Oracle screens.
6. An external audit before mainnet.
