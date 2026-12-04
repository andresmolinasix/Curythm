# Demo: one full life cycle of the Curated Liquidity Hook

Branch `demo/lifecycle` (local, not pushed). It is built from `main` b24d98b plus the reviewed held work (F3 + fix, D5, E1) and tonight's demo commits (vault-lite, E2-lite).

```
forge test --match-path test/e2e/Lifecycle.t.sol -vv
```

The test prints each step in plain words and checks it with assertions. The full suite passes: 855 tests, 0 failed, 23 skipped.

## The 8 steps

| # | What happens | What the run shows |
|---|---|---|
| 1 | A user deposits 10,000 USDC into the vault and gets shares | NAV is 10,000 USDC. The USDC is forwarded to the strategy. |
| 2 | The keeper deploys the idle USDC into a range around the price, keeping a 15% buffer | Range −4.7% / +4.3%. About 1,502 USDC stays idle. The RiskEngine sees the position's ETH exposure. |
| 3 | A signed oracle update (2 of 3 signers) records a +7 bps price move | The oracle price goes from 3,203 to 3,205. |
| 4 | Two swaps right after the move | A swap in the move's direction (buy ETH) pays **0.60%**. A swap against it (sell ETH) pays **0.30%**. |
| 5 | Accounting after each swap | The RiskEngine counts 2 swaps, 1 surcharged, with the fees for each. Because the ETH exposure is above the band, the hook emits **HedgeIntentRaised**. |
| 6 | A hedge keeper shorts the gap; the reporter records the position | A perp short of about 1.21 ETH is recorded. The next swap raises no new intent, because the gap is now inside the band. |
| 7 | The price leaves the range, then the keeper re-centres | The hook emits **OutOfRange** and `shouldRecentre()` returns yes. `recentre()` builds a new range around the new price. NAV changes only by the 5 bps swap cost. |
| 8 | The user redeems 10% of their shares from the buffer | NAV is about 10,128 USDC and includes the fees and surcharges (about 29 USDC). Hedge equity is shown next to NAV but not added to it. |

## Real vs simulated

**Real contracts:**
- the Uniswap v4 PoolManager;
- PriceOracle (signed updates, quorum, change bound);
- TimeWindowTrigger (12 s window, move > 5 bps, ×2.0);
- CuratedHook (dynamic fee, gas-capped call-outs, events);
- RiskEngine (counters, ETH exposure, hedge band);
- StrategyManager (E1 NAV and liquidity, plus E2-lite `deployIdle` / `shouldRecentre` / `recentre`);
- CuratedVault (vault-lite, ERC-4626).

**Simulated:**
- **External swap venue:** MockSwapAdapter at the oracle price minus 5 bps. It stands in for the real DEX/aggregator route.
- **Hedge venue and reporter:** MockHedgeReporter. The keeper's short is a direct report, with no Hyperliquid or Binance connection.
- **Oracle feed:** the test signs prices itself. The Binance feed and the off-chain submitter are not involved.
- **`PriceOracle.heldSince()`:** mocked to 0, meaning nothing is held. This is a placeholder until A4 lands.

## Demo-only shortcuts (removed in the rigorous process)

- **Vault-lite:** no withdrawal queue, and no dead shares seeded.
- **E2-lite:**
  - the re-centre triggers only when the price is outside the range (no edge-dwell rule, no minimum interval);
  - the empty pool is repriced to the oracle price inside the re-centre.
- **Tests:** the demo branch has not been through CI, coverage, Slither or the gas diff, and nothing in it is merged to `main`.

## Next (from tomorrow, the normal process)

1. Merge the held, reviewed work: F3, then D5, then E1. This needs the owner's decision on CI, because Actions is disabled until 2027-01-01.
2. A4 (held-update view on the oracle), which removes the `heldSince` mock.
3. Full E2: the edge-dwell rule, the minimum interval, range bounds, and confirming the reprice method. Then E5 (the full vault with the withdrawal queue), E6/E4, and F4.
4. The real swap adapter and the real hedge reporter (G-lane keepers on Hyperliquid), then the I1 end-to-end on a fork.
