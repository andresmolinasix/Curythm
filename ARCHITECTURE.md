# Curated Liquidity Hook — Architecture v1.5 (evidence-based)
 
> Proposed architecture for the Curated Route v1 (`research/curated_route_v1.md`). Every component is justified by a measured finding; every open question is a parameter or a pluggable module, never hard-coded. Status: **draft, pending the gates in §13**.
>
> **v1.5 changes (oracle push rule, owner decisions 2026-12-03; design note `design/changes/G1-oracle-typed-data.md`):** the oracle is pushed on a signal (> 5 bps 1 s ETHUSDT move), on a price deviation (> 10 bps from the last push, price only) and on a 300 s heartbeat, not every second (§6). The trigger reads `lastMove` whenever its age ≤ W; price staleness and NAV staleness are 360 s (§5, §9). EIP-712 typed data with narrow types; `sizeBps` = ceil; A2's on-chain move-consistency check dropped (§6). `maxChangeBps` = 150 with a defined recovery path (§6). Deposits and withdrawals carry a haircut equal to the deviation band (§9). Trigger `moveBps` bounded to [1, 50] (§12). Interfaces unchanged (values only).
>
> **v1.4 changes (interface freeze, T0.2):** no on-chain Reserve in v1: hedge margin is vault capital on the venue, counted as hedge equity, moved by the hedge keeper; first-loss reserve deferred (§2, §10). Kill switches become four independent guardian flags (§11). The oracle also publishes `sqrtPriceX96` (pool orientation), validated against the price on each update; `read()` returns 192 bytes (§5, §6). Every hook call-out uses one `SafeCall` library: exact-length, bounded-copy, full-cap-or-revert (§5). Withdrawal queue gets a configurable maximum processing time (§9). Interfaces frozen at tag `v1-frozen`; rule-to-interface map in `design/interface_map.md`.
>
> **v1.3 changes (repo review):** fail-open made concrete (gas-capped `staticcall` + return-data checks, oracle read included, §5); σ_1h and r moved off-chain to the keeper/monitor (§2, §4, §8); oracle freshness defined against whole-second `block.timestamp` (§6); ERC-4626 `maxWithdraw`/`maxRedeem` limited by the buffer (§9).
>
> **v1.2 changes (simplified vault):** one vault, **ERC-4626 only** (USDC asset), **Market-neutral class only**; USDC deposits only; withdrawals in USDC from an idle buffer, with a simple keeper-processed queue when the buffer is short. The Yield class, ETH entry (ERC-7575), async standard (ERC-7540) and ERC-6909 internal claims move to v1.1+ (§9).
>
> **v1.1 changes:** range management (re-centring) is a first-class, always-on module (§7); lending is optional and **off in v1** (§8); no stable-pool destination; vault accounting and withdrawals specified (§9); pool-depth bootstrapping added as a gate (§12). All money figures are per $10K of LP capital in range, a normalization unit (Greeks scale linearly with capital).
 
---
 
## 1. What the evidence fixes
 
| Finding (source) | Architectural consequence |
|---|---|
| Passive LPs lose to **latency arbitrage against a stale quote**; drift after 12 s ≈ 0 (Step 4 §4) | Defense = **pricing in `beforeSwap` from a fast CEX price signal**, not trader identity or size |
| **Direction is decisive**: with-move −5.8 / −8.8 bps, against-move +9.4 / +7.5 bps (Step 4 §1) | Surcharge is **directional**; counter-move flow keeps the base fee |
| **Sender classes don't persist**; 68–89% of volume via public routers (Step 4 §6) | **Sender-blind** pricing |
| Profit comes from the **surcharge on 0.30%**; tier switching loses (Task 3c); 0.05% + surcharge negative | **One pool, 0.30% base fee**; no multi-pool allocation |
| A position outside its range earns nothing and holds 100% of one token | **Re-centring is always on** (§7) |
| Regime pull removes losses but never creates profit; not selected when the surcharge works (Step 6) | Pull = **fallback mode** only |
| Range width changes the size of results, not their sign (README §5.3) | Fixed range width in v1 |
| Mode B perp hedge removes 98% of daily variance (Step 6) | **One Market-neutral vault** (the route's designed product); options out of v1 |
| Oracle 1 s late: small cost; 2 s late: ~¼ of the edge (Step 6) | **The move signal must land within the second** (pushed on the signal itself); the trigger uses `lastMove` for W s; the price is refreshed on deviation and heartbeat (§6) |
| Recapture ρ assumed, low confidence | Event hook point only; module in v2 |
| A hook can't move other LPs' positions (README §7.6) | **All liquidity owned by the strategy**; add/remove gated |
 
---
 
## 2. Components
 
```
                 ┌───────────── GOVERNANCE ──────────────┐
                 │ Timelock (parameters) · Guardian       │
                 │ (risk-reducing only: pause, k↓, pull)  │
                 └───────────────┬────────────────────────┘
                                 │
   LPs ─USDC deposit/redeem─▶ CuratedVault (ERC-4626,       ┌── Oracle updaters (N-of-M, ≤1 s)
                              Market-neutral, USDC buffer   │   Binance ETHUSDT ÷ USDCUSDT
                              + withdrawal queue) ──┐       │   + last-move record
                                                    ▼       ▼
                            ┌──────────────────────┐  ┌─────────────┐
                            │ StrategyManager       │◀▶│ PriceOracle │
                            │  · owns positions     │  └──────┬──────┘
                            │  · RangePolicy (§7)   │         │ read
                            │  · Fallback (pull)    │         ▼
                            └───────┬──────────────┘  ┌───────────────────────────────┐
                                    │ add/remove      │ CuratedHook                   │
                                    │ (only caller)   │  beforeSwap → ToxicityTrigger │
                                    ▼                 │  afterSwap  → RiskEngine      │
                          ┌───────────────────┐ cb    │  gates add/remove liquidity   │
                          │ Uniswap v4 pool   │◀─────▶│                               │
                          │ ETH/USDC 0.30%    │       └───────────────┬───────────────┘
                          │ dynamic-fee flag  │                       │ events
                          └───────────────────┘                       ▼
                    ┌────────────────────── KEEPERS (off-chain) ──────────────────────┐
                    │ Range keeper   (each minute: re-centre when out of range)        │
                    │ Hedge keeper   (Hyperliquid perp, reports fills on-chain)        │
                    │ Regime keeper  (FALLBACK ONLY: hourly r check, pull/restore)     │
                    │ Monitor        (markouts, kept share, kill criteria)             │
                    └───────────────────────────────┬──────────────────────────────────┘
                                                    ▼
                              Hedge margin on the venue (vault capital, in NAV;
                              first-loss reserve deferred to v1.1+)
              [LendingAdapter: optional, off in v1]
```
 
| Component | Responsibility | Where |
|---|---|---|
| **CuratedHook** | Fee per swap (via trigger); liquidity gate; risk accumulators; events | On-chain |
| **ToxicityTrigger** (pluggable) | Fee multiplier for a swap given oracle + pool state | On-chain |
| **PriceOracle** | Price, timestamp, last-move record; freshness | On-chain, fed by updaters |
| **StrategyManager** | Owns all positions; **RangePolicy** (re-centre); fallback pull/restore; NAV | On-chain |
| **CuratedVault** | One ERC-4626 vault (USDC), Market-neutral; idle USDC buffer; withdrawal queue | On-chain |
| **RiskEngine** | Cheap per-swap accumulators only: flagged/unflagged volume and fees, oracle age, Δ_book; kill-switch state | On-chain (hook library) |
| **Monitor (off-chain)** | σ_1h, σ_fee,24h, r, markouts, kept share; drives fallback and kill criteria through keeper/guardian roles | Off-chain |
| **Keepers** | Re-centre, hedge, fallback, monitoring | Off-chain |
| **Hedge margin** | Vault capital on the venue, counted as hedge equity; moved by the hedge keeper (`sendMarginToVenue` / `returnMarginFromVenue`). A separate first-loss Reserve is **deferred** (v1.1+) | Venue (reported on-chain) |
| **LendingAdapter** | Rehypothecation of idle capital | **Optional, off in v1** |
| **Governance** | Timelock; guardian for risk-reducing actions | On-chain |
 
---
 
## 3. The pool
 
| Item | Value | Evidence |
|---|---|---|
| Pair | native ETH / USDC (token0 = ETH) | Inventory |
| Fee | Dynamic-fee flag (0x800000); base LP fee **3000 pips** | Route v1 layer 1 |
| Tick spacing | 60 | Standard for 0.30% |
| Hook | CuratedHook (fixed at initialization) | v4 constraint |
| Liquidity | **Only the StrategyManager**; the pool's depth = vault TVL in range | Gate (§4) |
| Chain | **Open**: Base (backtested) or Unichain (low confidence) | Route v1 §7.4 |
| Protocol fee | Chain-dependent (Base: 500 pips on 0.30% since 2026-07-27); part of the taker's cost | Inventory |
 
---
 
## 4. Hook callbacks (v1)
 
| Callback | Logic |
|---|---|
| `beforeInitialize` | **Admin-only** (sender holds `DEFAULT_ADMIN_ROLE`: the deploy script) and the **whole PoolKey** must equal the constructor's: currency0 = native ETH, currency1 = USDC, dynamic-fee flag, tickSpacing = 60, hooks = this; a registered StrategyManager; one pool only (owner, 2026-12-03: blocks an init front-run) |
| `afterInitialize` | Bind the PoolKey (`PoolBound`); RiskEngine accumulators start at zero; oracle and trigger are already set by the constructor |
| `beforeAddLiquidity` | **Revert unless `sender == StrategyManager`** (it calls the PoolManager inside its own unlock callback) |
| `beforeRemoveLiquidity` | **Same gate** |
| `beforeSwap` | Pricing (§5); fail-open; bounded gas |
| `afterSwap` | Fail-open, gas-capped (same `SafeCall` pattern as §5). Update flagged/unflagged volume and fees, oracle age (no volatility math on-chain); recompute Δ_book from the strategy's positions (few positions, no tick walk); emit `SwapClassified`; emit `HedgeIntent` if \|Δ − hedge\| > band; emit `OutOfRange` when the tick leaves the active band; emit `Alert` on staleness |
 
**Not in v1:** return-delta callbacks, JIT liquidity, custom curve, fee skimming. The hook never moves swappers' tokens.
 
---
 
## 5. Pricing (`beforeSwap`)
 
```
(ok, data) = SafeCall.staticcallExact(oracle, ORACLE_GAS, read, 192)  // reverts only if the swap's own gas < cap·64/63
if (!ok) → return baseFee                                         // no code / revert / out of gas / wrong length
o = decode(data)                                                  // price, sqrtPriceX96, ts, lastMove{ts, direction, sizeBps}
if (block.timestamp − o.ts > maxOracleAge) → return baseFee       // price stale: 360 s (heartbeat + slack), §6
// the trigger judges the move by its own age (lastMove.timestamp within W), not by the price's age
(ok, data) = SafeCall.staticcallExact(trigger, TRIGGER_GAS, multiplier(zeroForOne, amountSpecified, poolSqrtPrice, o), 32)
if (!ok) → return baseFee
fee = clamp(baseFee × decode(data), minFee, maxFee)
return fee | OVERRIDE_FEE_FLAG
```
 
Fail-open must cover every failure Solidity `try/catch` does not: a target with no code, malformed return data, and out-of-gas in the callee. Hence one library, `SafeCall` (excessively-safe-call pattern), for the oracle, the trigger and every external call in `afterSwap`:

- low-level call with a gas cap and **no output buffer**, then `returndatasize() == expected` and a copy of exactly the expected bytes (no returnbomb);
- every wire field is full-width (`uint256`/`int256`), so any payload of the right length decodes without reverting; semantic checks fail open;
- **full cap or revert:** if the swap arrives with too little gas to forward the full cap (EIP-150 63/64), the swap reverts. Otherwise a swapper could set a gas limit that starves the oracle or trigger and fail open to the base fee. That revert is caused by the swapper's own gas limit, not by a dependency.
 
Direction (token0 = ETH): after an **up-move**, ETH **buys** (`zeroForOne == false`) are surcharged; after a **down-move**, ETH **sells** (`zeroForOne == true`) are surcharged.
 
| Trigger module | Rule | Status |
|---|---|---|
| `TimeWindowTrigger` | m = k if a > `moveBps` move happened within `W` s and the swap trades in its direction | **Default** (W = 12 s, moveBps = 5, k = 2.0) |
| `GapTrigger` | x = signed (pool pre-swap price vs oracle) − baseFee; m = k if x > δ | **Becomes default if the time window fails the strategic-response test** and its pre-registered test passes |
| `CounterMoveDiscount` | m < 1 for swaps against a recent move; discount ∈ [0.8, 1.0], default 1.0 (owner, 2026-12-03); the hook's minFee clamp still applies | Exploratory; off |
| `CompositeTrigger` | Combination of the above, evaluated in one contract (no child calls): if any enabled surcharge rule fires → the largest k; else if the discount fires → the discount; else 1x. A surcharged swap is never discounted (owner, 2026-12-03) | Later |
 
Triggers are swappable by governance without redeploying the pool. The StrategyManager's own swaps never go through this pool (§7).
 
---
 
## 6. Oracle (the critical dependency)
 
| Requirement | Why |
|---|---|
| Price = Binance ETHUSDT ÷ smoothed USDCUSDT (proposal 001) | Unbiased USDC reference |
| Last-move record: timestamp, sign, size of the latest > 5 bps 1 s move. Move = **ETHUSDT** 1 s log return r (not the reference price); `direction` = sign(r), +1 = ETH up in USD; `sizeBps` = **ceil**(\|r\| in bps), so `sizeBps > m` ⇔ \|r\| > m bps for whole-number m; `timestamp` = bar-close second | `TimeWindowTrigger` |
| **Signal freshness:** a new move is pushed in the same second it happens; the trigger then uses `lastMove` while its age ≤ W, whatever the price's age. **Price staleness:** `maxOracleAge` = 360 s (300 s heartbeat + 60 s slack); older → base fee | 2 s late costs ~¼ of the edge, so the *signal* must be immediate (same second, ideally the same block before the swap; Base runs 0.2 s blocks, timestamps are whole seconds). The price itself only needs to stay within the deviation band |
| Pushed by N-of-M signed updaters on three events: **signal** (new > 5 bps move), **deviation** (\|p − last pushed\| > 10 bps; updates price and `sqrtPriceX96`, carries `lastMove` unchanged), **heartbeat** (300 s; owner range 5–10 min). Not every second | A pull oracle fails: arbitrageurs won't post the price that surcharges them. Signal-only pushes keep cost low (G1: ~$1.20/day on the high-volatility fixture day, $0.28 median, before deviation pushes) |
| EIP-712 typed data with narrow types: `PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)`, domain `CuratedPriceOracle` / `1`; values range-checked before hashing; signatures sorted by signer; replay protection = strictly increasing timestamp. `read()` stays 192 bytes, full-width | Signers commit to exactly what the 2-slot packed storage holds (A1 gas budget) |
| Timestamps strictly increasing; reject timestamps more than `maxFutureDrift` ahead of `block.timestamp` (default 1 s; timelock-settable, ≤ 5 s; raised to 2 s through the timelock, not by a code change, if I2 finds honest pushes rejected; owner 2026-12-03) | Replay and future-dating protection |
| Move consistency is checked **off-chain** (G1 replay vs research; G4 monitor recomputes `lastMove` and alerts). No on-chain sign/size check against consecutive prices | The move is on ETHUSDT while the stored price is ETHUSDT ÷ U, and pushes are not 1 s apart |
| Updates ordered before swaps where possible (priority fees, several updaters, sub-block streams) | **Race risk**: a swap ordered before the update escapes the surcharge |
| Per-update bound `maxChangeBps` = 150 vs the last stored price (max observed between pushes 61.8 bps before deviation pushes; re-checked in I3). **Must not freeze the oracle after a real crash:** the bound scales with time (owner, 2026-12-03): allowed change = `maxChangeBps` + `recoveryRateBps` × Δt (Δt = seconds between the update's timestamp and the stored one), `recoveryRateBps` = 5 (timelock, [1, 100]); a 30% crash is admitted 570 s after the last accepted update, a seconds-long wick is rejected. An M-of-M bypass was rejected (all honest signers read the same feed). Quorum must stay a **majority**: M/2 < quorum ≤ M after every signer or quorum change. Updates older than `maxUpdateAge` = 60 s (timelock, [10, 300]) are rejected, which bounds a back-dated walk. Sanity check vs pool price | Bad-feed / manipulation protection without a liveness trap |
| Also publishes `sqrtPriceX96` in pool orientation (token0 = ETH, token1 = USDC, raw units); the oracle rejects updates where it disagrees with `price` by > 1 bp | The hook and the strategy compare with the pool without converting on every swap |
 
Operating cost on the target chain: G1 measured signal + heartbeat pushes; A3 measures `update` gas; the deviation-push count is re-measured by G1.
 
---
 
## 7. Range management (always on)
 
The position must stay where trades happen. A band that the price has left earns nothing and holds 100% of one token (e.g. a 3,500–4,000 band with ETH at $1,670 is all ETH, Δ at its maximum, zero fees).
 
| Element | v1 rule |
|---|---|
| **Width** | Fixed shape (README §12.3 range shape, ≈ −4.6% / +4.3% around the price); a parameter |
| **Re-centre trigger** | Price outside the band, or within `edgeBuffer` of an edge for `T_edge` minutes (hysteresis avoids churn) |
| **Check frequency** | Every minute (range keeper); `OutOfRange` event from `afterSwap` as a wake-up |
| **Method A (default): rebalance swap** | Remove liquidity → swap the token imbalance **on an external venue** (other pools / aggregator), never in the strategy's own pool → re-add centred. Slippage bound, private submission (anti-sandwich). Cost in the backtest: 6.25 bps on the imbalance |
| **Method B (cheaper, to test): one-sided re-centre** | Re-add the surplus token as a one-sided band just beyond the price, so organic flow converts it while paying fees; no swap cost, slower |
| **Hedge coupling** | Re-centring changes Δ (back to ≈ 50/50) → emit `HedgeIntent` right after |
| **Volatility interaction** | In volatile hours re-centring is more frequent; that cost is part of the route's P&L, and the fallback (§8) caps it |
 
---
 
## 8. Fallback mode (pull) and idle capital
 
| Element | v1 rule |
|---|---|
| Activation | Only via kill criteria (kept share of flagged volume < 50%, or flagged markout < 0 for 2 weeks), or the guardian |
| Rule while active | Each hour the **monitor (off-chain)** computes r = σ_1h / σ_fee,24h; r > θ_pull (0.5) → remove liquidity and hold tokens; r ≤ θ_pull → restore (re-centred) |
| Where pulled capital goes | **Held in the StrategyManager as plain ETH/USDC** (no swap, no other pool). The perp hedge keeps Δ neutral without selling ETH |
| Lending | `LendingAdapter` exists as an interface; **off in v1**. If enabled later: one blue-chip USDC market on the chain, capped, with instant-withdrawal liquidity checked before each deposit (restoring must never wait on lending utilization) |
| Stable pools (e.g. USDC/USDT) | **Not used**: conversion costs both ways, it's a directional bet, and the hedge already neutralizes Δ |
 
---
 
## 9. Vaults and accounting
 
**Principle:** one standard per job, nothing extra in v1.
 
| Item | v1 rule |
|---|---|
| Standard | **ERC-4626 only** (OpenZeppelin implementation), asset = USDC |
| Share class | **One: Market-neutral** (LP position + perp hedge). The Yield class is the same contract without the hedge (v1.1+) |
| NAV | LP position + idle tokens valued at the **oracle price** (not the pool price) + hedge equity (keeper-reported, bounded) + margin in transit to/from the venue − accrued costs. Deposits/withdrawals rejected if the oracle is older than 360 s (heartbeat + slack) or pool vs oracle deviation > bound (set in E1). **Haircut** h = the oracle deviation band (10 bps): deposits are priced at NAV·(1 + h), withdrawals and queued redemptions at NAV·(1 − h); the difference stays in the vault, so a stale-within-band price can't be arbitraged |
| Deposits | **USDC only**, synchronous (`deposit`/`mint`). Capital is added to the position at the next re-centre or in batches; the strategy builds the ETH side itself (external swap, slippage-bounded) |
| USDC buffer | A target share of NAV kept idle in USDC (default 15%, range 10–20%) to pay withdrawals instantly |
| Withdrawals | **Instant** (`withdraw`/`redeem`) while the buffer covers them; `maxWithdraw`/`maxRedeem` report only what the buffer can pay now (ERC-4626 compliance). Otherwise a **simple queue**: `requestRedeem(shares)` locks shares; the keeper reduces the hedge and the position, then calls `processQueue()`; users `claim()` USDC. FIFO; no cancellation in v1. Shares are priced when processed. **Maximum queue time** `maxQueueDelay` (default 24 h, 1 h–7 d): an older pending head is *overdue*, after which anyone may call `processQueue()` and the monitor alerts |
| Slippage protection | Min-out checks in the router / front end (no ERC-5143) |
| Inflation attack | Seeded dead shares at deployment (OZ virtual shares/offset) |
| Cap | Deposit cap from the capacity gate (§13) |
| Invariant | Vault NAV = strategy NAV; rounding always favors the vault |
 
**Deferred to v1.1+ (add only when needed):**
 
| Addition | Trigger to add it |
|---|---|
| Yield class (unhedged) | Demand for ETH-exposed capital after the pilot |
| ERC-7540 async (+ ERC-7887 cancel) | The custom queue grows complex, or integrators require the standard |
| ERC-7575 (ETH entry, multi-asset) | Users want to deposit ETH directly |
| ERC-6909 internal claims in the PoolManager | Re-centring gas becomes a noticeable share of P&L |
| In-kind (ETH + USDC) redemption | Large holders prefer avoiding swap costs |
| Revoke-only oracle-signer path (guardian multisig, quorum-safe) | The 48 h signer rotation proves too slow in an incident or the I-phase review (owner, F2: not in v1) |
 
---
 
## 10. Hedge (Mode B)
 
- One perp position on Hyperliquid for the vault's Δ; band 0.5 ETH per $10K.
- Keeper executes; fills reported on-chain (signed, bounded); hedge equity enters vault NAV.
- Queued withdrawals: the keeper reduces the hedge first, then the position, then processes the queue.
- **Margin is vault capital on the venue** (no on-chain Reserve in v1). The hedge keeper moves USDC strategy → venue (`sendMarginToVenue`, capped per call) and back (`returnMarginFromVenue`); reports carry the venue margin balance and cumulative deposits/withdrawals so NAV can count USDC in transit. Top-up rule README §11 F5 applies to this margin. A first-loss Reserve is **deferred** to v1.1+.
- Trust disclosure: the venue account is operated off-chain in v1. v2 option: HyperEVM + CoreWriter.
 
---
 
## 11. Safety, kill switches and governance
 
| Layer | Mechanism |
|---|---|
| Fail-open | Trigger/oracle error → base fee; user swaps never revert because of the hook |
| On-chain | Stale oracle → base fee; guardian flags (below), each risk-reducing only |
| Guardian flags (independent) | `surchargeMode` {normal, reduced (k = 1.5), off}: kept share < 75% → reduced, < 50% → off · `fallbackActive`: flagged markout < 0 over 2 weeks, kept share < 50%, or oracle > 2 s sustained · `depositsPaused`: 30-day P&L < 0 for 2 months · `exitMode`: 90-day P&L < 0 (CI excludes 0) → pull, block restore, pause deposits; withdrawals stay open. Tighten: guardian or monitor; relax: timelock only |
| Off-chain monitor → guardian | Computes the Route v1 §5 metrics and calls the guardian's tighten functions |
| Parameters | Timelock; bounds enforced in code |
| Liquidity gate | Only the StrategyManager adds/removes → no third-party JIT |
 
Threat model (`design/threat_model.md`): oracle staleness/manipulation and ordering race; timing games (waiting out W); sandwiching re-centring swaps; NAV manipulation via pool price; keeper failure; venue failure / margin call; governance abuse; depth too low to attract routed flow; plus implementation threats (hook revert DoS, returnbomb, gas starvation to escape the surcharge, margin in transit, queue liveness).
 
---
 
## 12. Parameters (defaults from Route v1)
 
| Parameter | Default | Range / rule | Changed by |
|---|---|---|---|
| baseFee | 3000 pips | fixed per pool (v1) | — |
| trigger | TimeWindowTrigger | {TimeWindow, Gap, Composite} | Timelock |
| W / moveBps | 12 s / 5 bps | W ∈ {1, 2, 5, 12}; moveBps ∈ [1, 50] (wider needs a proposal); the updater's signal threshold `MOVE_BPS` always equals the trigger's `moveBps`, changed together, asserted by the deploy/parameter scripts and monitored (owner, 2026-12-03) | Timelock |
| k | 2.0 | 1.0–2.0 (k > 2 needs a proposal) | Timelock; guardian may lower |
| δ (Gap) | TBD (pre-registration); no default | signed pips, [−1_000, 2_000] (−10 … +20 bps); wider needs a proposal | Timelock |
| maxOracleAge (price) | 360 s hard (heartbeat + 60 s slack); `oracleAlertAge` 330 s (between the 300 s heartbeat and the 360 s hard limit, so a normal heartbeat delay doesn't alert). **Invariant (owner, 2026-12-03): heartbeat < `oracleAlertAge` < `maxOracleAge`** (today 300 < 330 < 360). `oracleAlertAge < maxOracleAge` is enforced on-chain wherever both are readable (hook `setConfig`; RiskEngine setter and `bind`, via `hook.config()`); the lower bound (> heartbeat, an off-chain value) and RiskEngine's value == the hook's are asserted in D5 tests and in the deploy/parameter-change scripts, so a timelock change to either value can't leave them inconsistent | — | Timelock |
| oracle push rule | signal (> moveBps move) + deviation 10 bps + heartbeat 300 s | heartbeat 5–10 min | Off-chain (G1); deviation band also sets the haircut |
| maxChangeBps | 150 | with a recovery path (A1) | Timelock |
| NAV staleness | 360 s | = maxOracleAge | Timelock |
| deposit/withdraw haircut | = deviation band (10 bps) | — | Timelock |
| range width | §12.3 shape (≈ −4.6% / +4.3%) | — | Timelock |
| edgeBuffer / T_edge | TBD (backtest) | — | Timelock |
| re-centre method | A (external swap) | {A, B} | Timelock |
| θ_pull | 0.5 | fallback only | Timelock |
| fallback active | false | via kill criteria / guardian | Guardian, Timelock |
| reduced multiplier | 1.5× | < normal cap | Timelock |
| maxQueueDelay | 24 h | 1 h–24 h (owner, F2 2026-12-03: with the 48 h timelock floor, a queued LP can always exit before a change lands) | Timelock |
| timelock minDelay | 48 h | [48 h, 14 d], enforced in code (`CuratedTimelock`: constructor and `updateDelay`) | Timelock (its own delayed op) |
| max margin transfer | TBD (pilot) | per call | Timelock |
| **Swap-path gas targets** | call-outs (oracle + trigger + RiskEngine) spend **≤ 60k** per swap; integrator margin **≤ 120k**; `recordSwap` **≤ 40k** (packed storage, no loops) | asserted by `test/gas/CallOutGas.t.sol` (`test_gas_beforeSwap_*`, `test_gas_afterSwap_*`); budget in `test/utils/GasBudget.sol` | Owner (raising a target needs a design note) |
| oracleGas / triggerGas / riskGas | ≈ 2× measured in-cap cost (set in D5, confirmed in I5). Budget: 6k / 5.5k / 36.5k measured → caps 12k / 11k / 73k (owner, 2026-12-03: 1.5k moved from RiskEngine to the trigger for `CompositeTrigger`). Oracle cap = 2× the measured worst case: A3 measured 5,386 → ≈ 10.8k, set in D4/D5 with the other caps (owner, 2026-12-03) | Σ caps ≤ 96k, because margin = (Σ caps × 64/63 + 15k) × (64/63)⁴ ≤ 120k (≈ 119.8k at the budget caps) | Timelock |
| lending enabled | false | — | Timelock |
| hedge band | 0.5 ETH per $10K | 0.5–1.0 | Timelock |
| USDC buffer target | 15% of NAV | 10–20% | Timelock |
| deposit cap | **TBD (capacity gate)** | — | Timelock |
 
---
 
## 13. Gates before the design is final
 
| Gate | Decides | If it fails |
|---|---|---|
| **Strategic-response test** (arbitrageurs wait out W) | Default trigger | `GapTrigger` default (if its test passes), else fallback + hedge with lower expectations |
| **Capacity analysis** | Deposit cap, pilot size | Cap TVL where the per-$10K return stays positive |
| **Depth bootstrapping** | Whether routers send enough flow to a pool whose only LP is the vault | Minimum pilot TVL; route-integration checks (quoters, aggregators) before launch |
| **Re-centring method B test** | Default re-centre method | Keep method A |
| Unichain full history | Chain | Deploy on Base |
| Elasticity (live) | k | Kill criteria step k down / off |
 
---
 
## 14. Roadmap
 
| Phase | Scope |
|---|---|
| 0. Build + replay | Contracts per this document; simulation harness replaying historical swaps through `beforeSwap` and the RangePolicy; differential tests vs `test/reference/lp_math.py` and `test/fixtures/vectors.json` (README §12) |
| 1. Pilot | Capped TVL on one chain; measure kept share of flagged volume, routed flow mix, oracle-race losses, re-centring cost |
| 2. Scale | Raise cap toward capacity while kill criteria stay green |
| 3. v1.1+ | Vault additions from §9 as their triggers are met (Yield class, ERC-7540, ERC-7575, ERC-6909 claims, in-kind redemption); first-loss Reserve |
| 4. v2 | Recapture (backrun + donate), counter-move discount, lending, Mode C options, HyperEVM hedge path, JIT/custom-curve research |
 