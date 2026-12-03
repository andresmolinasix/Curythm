# Sequences — Curated Liquidity Hook v1

The flows the system must support, written against the T0.2 interfaces. **I1 covers every sequence here** (BACKLOG §4). Each one lists the actors, the calls in order, and the checks an integration test must assert.

Actors: **LP** (vault depositor), **Swapper** (via any router), **Updater** (oracle signer/relayer), **RangeKeeper**, **HedgeKeeper**, **Monitor** (off-chain metrics, MONITOR_ROLE), **Guardian**, **Timelock**. Contracts: `Vault` (ICuratedVault), `Strategy` (IStrategyManager), `Hook` (ICuratedHook), `PM` (v4 PoolManager), `Oracle` (IPriceOracle), `Trigger` (IToxicityTrigger), `Risk` (IRiskEngine), `Reporter` (IHedgeReporter), `Adapter` (ISwapAdapter), `GuardianC` (IGuardian).

| # | Sequence | Covered by |
|---|---|---|
| S1 | Deploy and initialize | I1, I2 (`script/Deploy.s.sol`) |
| S2 | Oracle update | A1, I1 |
| S3 | Swap: base fee or surcharge | D3, D4, I1 |
| S4 | Swap: fail-open paths | D3, D4, I4 |
| S5 | USDC deposit | E5, I1 |
| S6 | Re-centre (method A) with idle deployment | E2, E7, I1 |
| S7 | Hedge: intent → venue → report | C3, E6, G3, I1 |
| S8 | Instant withdrawal from the buffer | E5, I1 |
| S9 | Queued withdrawal | E5, G3, I1 |
| S10 | Fallback pull / restore | E4, G4, I1 |
| S11 | Guardian flags: tighten and relax | F3, F4, I1 |
| S12 | Parameter change through the timelock (incl. trigger swap) | F2, D5, I1 |
| S13 | Hedge margin transfer strategy ↔ venue | E6, G3, I1 |

---

## S1 Deploy and initialize

```mermaid
sequenceDiagram
    participant D as Deployer
    participant TL as Timelock
    participant H as Hook
    participant S as Strategy
    participant V as Vault
    participant PM as PoolManager
    D->>TL: deploy TimelockController (admin = governance)
    D->>D: deploy Oracle, Trigger, Risk, Reporter, Adapter, GuardianC
    D->>H: CREATE2 at mined address (exactly V1_FLAGS)
    D->>S: deploy Strategy(hook, oracle, risk, reporter, adapter)
    D->>V: deploy Vault(USDC, strategy) + seed dead shares
    D->>H: registerStrategyManager(S)
    D->>PM: initialize(PoolKey{ETH, USDC, DYNAMIC_FEE_FLAG, 60, H}, sqrtPrice from oracle)
    PM->>H: beforeInitialize → sender holds DEFAULT_ADMIN_ROLE; whole PoolKey == constructor's (ETH, USDC, dynamic fee, 60, this); strategy registered; not yet bound
    PM->>H: afterInitialize → bind PoolKey (PoolBound)
    D->>D: Risk.bind(H, S, Reporter) (one-time, DEFAULT_ADMIN_ROLE; writes storage sentinels)
    D->>D: assert everything: bound addresses read back, PoolBound key, parameters
    D->>D: grant roles (GUARDIAN, KEEPER, MONITOR, ORACLE_SIGNER, HEDGE_REPORTER); renounce deployer admin
```

Checks: `script/Deploy.s.sol` does deploy → initialize → bind RiskEngine → assert everything → role grants → renounce in one script (owner, 2026-12-03), and aborts before the renounce if any step failed. After the handover, bind reverts and the deployer's initialize reverts. The timelock (the new admin) may initialize a hook that is still unbound (recovery path); after binding, initialize reverts for everyone, the timelock included. No deployment, testnet included, until D5's setter bounds are merged (owner, 2026-12-03). Initialization reverts for a non-admin sender, any PoolKey field differing from the constructor's (currencies, static fee, tickSpacing ≠ 60, hooks), no registered strategy, or a second pool after binding (everyone, the timelock included). E1's pool-vs-oracle deviation guard rejects the first liquidity add if the starting price is off, so a wrong initial price never receives liquidity. The hook address has exactly `V1_FLAGS`. After setup only the timelock holds `DEFAULT_ADMIN_ROLE`.

## S2 Oracle update

```mermaid
sequenceDiagram
    participant U as Updaters (N-of-M)
    participant R as Relayer (any)
    participant O as Oracle
    U->>U: price = ETHUSDT ÷ smoothed USDCUSDT; sqrtPriceX96 in pool orientation; lastMove from ETHUSDT 1 s returns (ceil sizeBps)
    U->>U: push only on signal (new move), deviation (|p − last| > 10 bps) or heartbeat (300 s)
    U->>R: EIP-712 signatures over PriceUpdate
    R->>O: update(u, sigs sorted by signer)
    O->>O: quorum, distinct signers, monotonic ts, ts ≤ now + drift, |Δp| ≤ maxChangeBps, direction ∈ {-1,0,1},
    O->>O: sqrtPriceX96 within SQRT_PRICE_TOLERANCE_BPS (1 bp) of sqrt(price·1e6/1e36)·2^96
    O-->>R: PriceUpdated
```

Checks: every rejection path reverts with its error, including `SqrtPriceMismatch` and the `maxChangeBps` bound, and the bound's recovery path accepts a genuine crash. `read()` never reverts and returns exactly 192 bytes. A **signal** update must land in the same second as the move, ideally the same block before the swaps it should price (ARCHITECTURE §6). Deviation and heartbeat updates only keep the price within the band.

## S3 Swap: base fee or surcharge

```mermaid
sequenceDiagram
    participant W as Swapper/Router
    participant PM as PoolManager
    participant H as Hook
    participant O as Oracle
    participant T as Trigger
    participant K as Risk
    W->>PM: swap(key, params)
    PM->>H: beforeSwap
    H->>H: gasleft() ≥ oracleGas·64/63 + 5000, else revert SafeCall__InsufficientGas
    H->>O: SafeCall.staticcallExact(oracle, oracleGas, read(), 192)
    H->>H: price age = block.timestamp − o.ts ≤ maxOracleAge (360 s)? (the trigger judges lastMove's own age vs W)
    H->>T: SafeCall.staticcallExact(trigger, triggerGas, multiplier(zeroForOne, amount, sqrtP, o), 32)
    H->>H: m' = min(m, maxMultiplierWad); fee = clamp(baseFee·m', minFee, maxFee)
    H-->>PM: (selector, 0, fee | OVERRIDE_FEE_FLAG)
    PM->>PM: execute swap at fee
    PM->>H: afterSwap(delta)
    H->>K: SafeCall.callExact(risk, riskGas, recordSwap(SwapRecord), 192)
    H-->>H: emit SwapClassified; if HEDGE_NEEDED emit HedgeIntentRaised; if LEFT_RANGE emit OutOfRange; Alert if price age > 330 s
    H-->>PM: (selector, 0)
```

Checks: after an up-move within W, an ETH buy (`zeroForOne == false`) pays k × base and an ETH sell pays base. The reverse holds after a down-move. `SwapClassified.flagged` matches. RiskState counters move by the swap's volume and fees.

## S4 Swap: fail-open paths

| Failure | Detected by | Fee | Event |
|---|---|---|---|
| Oracle has no code | `returndatasize() != 192` (call succeeds with 0 bytes) | base | `Alert(ORACLE_FAILED)`, reason `ORACLE_FAILED` |
| Oracle reverts / runs out of gas | `ok == false` | base | same |
| Oracle returns the wrong length | length check | base | same |
| Oracle price 0 or direction ∉ {−1,0,1} | post-decode validation | base | same |
| Oracle price older than `maxOracleAge` (360 s) | `block.timestamp − ts` | base | `Alert(ORACLE_STALE)`, reason `ORACLE_STALE` |
| Oracle price older than `oracleAlertAge` (330 s) but within 360 s | same | priced | `Alert(ORACLE_AGE)` |
| Trigger fails (any of the above) | `ok`/length | base | `Alert(TRIGGER_FAILED)`, reason `TRIGGER_FAILED` |
| Surcharge paused | `surchargePaused()` | base | reason `SURCHARGE_PAUSED` |
| RiskEngine fails | `ok`/length | unchanged | `Alert(RISK_FAILED)`; no hedge/range events this swap |
| Callee returns a huge payload (returnbomb) | `SafeCall`: no output buffer, `returndatasize()` checked, at most the expected bytes copied | base | as for the wrong length |
| Swapper sends too little gas for the full cap | `SafeCall` pre-check `gasleft() < cap·64/63 + 5000` | — | **swap reverts** `SafeCall__InsufficientGas` |

Checks: in every row except the last the user's swap succeeds (I4 runs each row against `FailureModes`). The last row is deliberate: a dependency can never make a swap revert, but a swapper can't starve the oracle or trigger call to fail it open and skip the surcharge (threat T22).

## S5 USDC deposit

```mermaid
sequenceDiagram
    participant LP
    participant V as Vault
    participant S as Strategy
    LP->>V: deposit(assets, receiver)
    V->>S: totalNav() (reverts if oracle stale / pool–oracle deviation / hedge report stale)
    V->>V: check !depositsPaused, assets ≤ maxDeposit (cap); shares = previewDeposit (rounds down)
    V->>S: transfer USDC; onDeposit(assets)
    S-->>S: idle USDC ↑ (deployed at next re-centre / batch, S6)
    V-->>LP: shares (Deposit event)
```

Checks: `totalAssets()` rises by `assets`. The vault's own USDC balance stays equal to `reservedAssets()`. Deposits revert while paused, above the cap, or while the NAV guard trips.

## S6 Re-centre (method A) with idle deployment

```mermaid
sequenceDiagram
    participant RK as RangeKeeper
    participant H as Hook
    participant S as Strategy
    participant PM as PoolManager
    participant A as Adapter
    participant K as Risk
    H-->>RK: OutOfRange (wake-up) or 1-minute poll
    RK->>S: shouldRecentre() → (true, reason)
    RK->>S: recentre(RecentreParams{minOut, swapData, deadline}) (private submission)
    S->>PM: unlock → unlockCallback: modifyLiquidity(−L) (hook gate passes: sender == S)
    S->>A: swap(imbalance → target 50/50 at oracle price, minOut)
    S->>S: check amountOut ≥ minOut and slippage ≤ maxSlippageBps
    S->>PM: unlock → unlockCallback: modifyLiquidity(+L') at targetRange(), incl. idle USDC above the buffer target
    S->>K: setPosition(newPosition, idleEth)
    S-->>RK: Recentred, IdleDeployed, HedgeIntentRaised
```

Checks: the new range equals `targetRange()`. The buffer stays within its target band. NAV changes only by swap costs. A third party calling `PM.modifyLiquidity` reverts `NotStrategyManager`. Out-of-range starting positions (3,500–4,000 band at 1,670) re-centre correctly.

## S7 Hedge: intent → venue → report

```mermaid
sequenceDiagram
    participant H as Hook / Strategy
    participant HK as HedgeKeeper
    participant VN as Venue (Hyperliquid)
    participant R as Reporter
    participant K as Risk
    H-->>HK: HedgeIntentRaised{deltaBook, hedge, gap, band}
    HK->>VN: resize perp to −deltaBook (taker)
    HK->>R: report(HedgeReport{position, equity, marginBalance, funding, cumDeposits, cumWithdrawals, ts, nonce}, sig)
    R->>R: signature, nonce↑, ts monotonic, |Δequity|, |Δposition| within bounds, cumulative counters never decrease
    R->>K: setHedgePosition(position)
```

Checks: out-of-bounds reports revert. After a report, `RiskState.hedgePosition` matches. If the report goes stale, `hedgeEquity()` reverts, which blocks NAV-priced deposits and withdrawals.

## S8 Instant withdrawal from the buffer

```mermaid
sequenceDiagram
    participant LP
    participant V as Vault
    participant S as Strategy
    LP->>V: maxWithdraw(owner) = min(owner's assets, strategy.idleUsdc())
    LP->>V: withdraw(assets ≤ max) / redeem(shares ≤ maxRedeem)
    V->>V: burn shares (rounds up for withdraw)
    V->>S: payWithdrawal(receiver, assets)
    S-->>LP: USDC
```

Checks: amounts above `maxWithdraw`/`maxRedeem` revert, as ERC-4626 requires. The buffer never goes negative.

## S9 Queued withdrawal

```mermaid
sequenceDiagram
    participant LP
    participant V as Vault
    participant HK as HedgeKeeper
    participant VN as Venue
    participant S as Strategy
    LP->>V: requestRedeem(shares, receiver) → id (shares moved into vault custody; requestedAt = now)
    HK->>V: pendingShares() → USDC needed
    HK->>VN: reduce the hedge first
    HK->>S: reducePosition(usdcNeeded, params) (remove liquidity, swap ETH→USDC externally)
    alt head processed within maxQueueDelay
        HK->>V: processQueue(maxRequests) (KEEPER_ROLE)
    else head overdue (isOverdue(head))
        LP->>V: processQueue(maxRequests) (anyone)
    end
    V->>V: FIFO: assets = previewRedeem(shares) at current NAV; stop at the first unpayable
    V->>S: payWithdrawal(vault, assets); reservedAssets += assets; processedAt = now
    LP->>V: claim(id)
    V-->>LP: USDC (RedeemClaimed)
```

Checks: locked shares can't be transferred or redeemed twice. Requests are processed strictly in order. Claims pay exactly the processed amount. There is no cancellation. `reservedAssets` is excluded from `totalAssets()`.

**Maximum queue time.** `maxQueueDelay` (default 24 h, timelock-settable within 1 h–7 d) is the target from `requestedAt` to `processedAt`. While the head request is overdue, `processQueue` is open to anyone, so a dead keeper can't hold LPs hostage; it still pays only what the strategy's idle USDC covers. The monitor alerts when any request is overdue. Checks: a non-keeper call reverts `NotKeeperAndNotOverdue` before the deadline and succeeds after it; `isOverdue` flips exactly at `requestedAt + maxQueueDelay + 1`.

## S10 Fallback pull / restore

```mermaid
sequenceDiagram
    participant M as Monitor
    participant G as GuardianC
    participant H as Hook
    participant S as Strategy
    M->>G: activateFallback(reason) (flagged markout < 0, kept share < 50%, or oracle age > 2 s sustained)
    G->>S: setFallbackActive(true)
    loop each hour
        M->>M: r = σ_1h / σ_fee,24h (off-chain)
        alt r > θ_pull (0.5)
            M->>S: pull() → remove all liquidity, hold ETH/USDC (LiquidityPulled, HedgeIntentRaised)
        else r ≤ θ_pull and pulled
            M->>S: restore(params) → re-add centred at oracle price (LiquidityRestored, HedgeIntentRaised)
        end
    end
```

Checks: `pull()` reverts unless the fallback is active. `restore()` reverts in exit mode. A pull→restore round trip conserves value minus costs (E4). Pulled capital stays in the strategy; nothing goes to lending in v1.

## S11 Guardian flags: tighten and relax

Four **independent** flags in `GuardianC` (no ordering between them). Each has its own Route v1 §5 trigger and its own target. Setting one never changes another, except that `enterExit` also pauses deposits.

| Flag | Trigger (monitor, Route v1 §5) | Tighten (multisig or monitor; `enterExit` multisig only) → applied to | Relax (provenance: multisig if monitor-set, else timelock) |
|---|---|---|---|
| `surchargeMode` NORMAL → REDUCED | kept share of flagged volume < 75% for 2 weeks | `tightenSurcharge(REDUCED)` → `Hook.setMaxMultiplier(reducedMultiplierWad)` (1.5×) | `relaxSurcharge(NORMAL)` |
| `surchargeMode` → OFF | kept share < 50% | `tightenSurcharge(OFF)` → `Hook.setSurchargePaused(true)` | `relaxSurcharge(REDUCED or NORMAL)` |
| `fallbackActive` | flagged 60 s markout < 0 over 2 weeks; kept share < 50%; oracle age > 2 s sustained | `activateFallback` → `Strategy.setFallbackActive(true)` | `deactivateFallback` |
| `depositsPaused` | rolling 30-day hedged P&L < 0 for 2 consecutive months | `pauseDeposits` → `Vault.setDepositsPaused(true)` | `unpauseDeposits` |
| `exitMode` | rolling 90-day hedged P&L < 0, 95% CI excludes 0 | `enterExit` (multisig only) → `Strategy.setExitMode(true)` (pulls liquidity, blocks `restore`) + deposits paused; withdrawals stay open | `leaveExit`, timelock only (deposits stay paused until `unpauseDeposits`) |

```mermaid
sequenceDiagram
    participant M as Monitor
    participant G as GuardianC
    participant X as Hook / Strategy / Vault
    participant TL as Timelock
    M->>G: tightenSurcharge(REDUCED, reason)
    G->>X: Hook.setMaxMultiplier(1.5e18)  (same tx)
    G-->>M: SurchargeModeSet(NORMAL, REDUCED)
    M->>G: pauseDeposits(reason)
    G->>X: Vault.setDepositsPaused(true)  (surcharge mode unchanged)
    Note over G: setBy(DEPOSITS) = MONITOR
    participant MS as Multisig
    MS->>G: unpauseDeposits(reason)  (monitor-set: no timelock)
    G->>X: Vault.setDepositsPaused(false)
    MS->>G: activateFallback(reason)
    G->>X: Strategy.setFallbackActive(true)
    TL->>G: deactivateFallback(reason)  (multisig-set: timelock only)
    G->>X: Strategy.setFallbackActive(false)
```

Checks: each flag changes only its own target. `tightenSurcharge` reverts `NotTightening` unless the mode goes up; `relaxSurcharge` reverts `NotRelaxing` unless it goes down. Roles (owner, F1, 2026-12-03; design/roles.md, design/changes/F1.md): only the Guardian contract (`GuardianC`) holds GUARDIAN_ROLE on the hook, strategy and vault; the guardian multisig and the monitor hold roles on `GuardianC`. The monitor relaxes nothing and can't call `enterExit`; the multisig clears flags the monitor set without the timelock; flags the multisig set, and exit mode, relax only through the timelock; `setBy(flag)` gives the provenance; re-asserting a set flag reverts for everyone. Withdrawals are never role-pausable. The multisig can `revokeKeeper` (revoke only, never grant). The target's state equals the flag after every call (T21).

## S12 Parameter change through the timelock

```mermaid
sequenceDiagram
    participant Gov as Governance
    participant TL as Timelock
    participant X as Hook / Strategy / Vault / Oracle / Risk / Reporter
    Gov->>TL: schedule(target, setX(newValue), delay)
    Note over TL: minDelay elapses
    Gov->>TL: execute
    TL->>X: setX(newValue) — reverts *ParameterOutOfBounds if outside code bounds
    X-->>Gov: XSet event
```

Includes swapping the trigger (`setTrigger`) without redeploying the pool, and changing W/moveBps/k on the trigger. Checks: no setter is callable except through the timelock (or the guardian for its risk-reducing subset), and bounds hold (k ≤ 2.0, W ∈ {1, 2, 5, 12}, buffer 10–20%).

## S13 Hedge margin transfer strategy ↔ venue

No on-chain Reserve in v1: margin is vault capital. It sits on the venue (counted in `hedgeEquity`) or in the strategy (counted in `idleUsdc`), and NAV counts USDC in transit exactly once.

```mermaid
sequenceDiagram
    participant HK as HedgeKeeper
    participant S as Strategy
    participant VN as Venue (Hyperliquid)
    participant R as Reporter
    Note over HK: margin below the top-up rule (README §11 F5), or above target
    alt top-up
        HK->>S: sendMarginToVenue(amount) (KEEPER_ROLE, ≤ maxMarginTransferUsdc, venue set)
        S->>VN: USDC to venueDepositAddress; marginSent += amount
        S-->>HK: MarginSentToVenue(venue, amount, marginSent)
    else withdraw margin (e.g. to refill the buffer for the queue)
        HK->>VN: withdraw USDC to the keeper
        HK->>S: returnMarginFromVenue(amount) (USDC pulled from keeper); marginReturned += amount
        S-->>HK: MarginReturnedFromVenue(from, amount, marginReturned)
    end
    HK->>R: report(... marginBalance, cumulativeDeposits, cumulativeWithdrawals ...)
    Note over S: marginInTransit = (marginSent − cumDeposits) + (cumWithdrawals − marginReturned)
```

Checks: transfers above the cap revert `MarginTransferTooLarge`; sending with no venue address reverts `VenueNotSet`. While USDC is in transit, `nav().marginInTransit` holds it and NAV is unchanged by the transfer. Reports with a decreasing cumulative counter revert `CumulativeDecreased`. In exit mode only `returnMarginFromVenue` is useful; sending margin is still allowed so the hedge can be closed safely.
