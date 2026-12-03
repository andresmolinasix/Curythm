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
| S11 | Kill-switch escalation and guardian actions | F3, F4, I1 |
| S12 | Parameter change through the timelock (incl. trigger swap) | F2, D5, I1 |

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
    PM->>H: beforeInitialize → checks fee flag, spacing 60, strategy registered
    PM->>H: afterInitialize → bind PoolKey (PoolBound)
    D->>D: grant roles (GUARDIAN, KEEPER, MONITOR, ORACLE_SIGNER, HEDGE_REPORTER); renounce deployer admin
```

Checks: initialization reverts for a static fee, tickSpacing ≠ 60, no registered strategy, or a second pool. The hook address has exactly `V1_FLAGS`. After setup only the timelock holds `DEFAULT_ADMIN_ROLE`.

## S2 Oracle update

```mermaid
sequenceDiagram
    participant U as Updaters (N-of-M)
    participant R as Relayer (any)
    participant O as Oracle
    U->>U: price = ETHUSDT ÷ smoothed USDCUSDT; lastMove from 1 s returns
    U->>R: EIP-712 signatures over PriceUpdate
    R->>O: update(u, sigs sorted by signer)
    O->>O: quorum, distinct signers, monotonic ts, ts ≤ now + drift, |Δp| ≤ maxChangeBps, direction ∈ {-1,0,1}
    O-->>R: PriceUpdated
```

Checks: every rejection path reverts with its error. The update must land in the same second as the swaps it should price, ideally the same block before them (ARCHITECTURE §6).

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
    H->>O: staticcall{gas: oracleGas} read() — expect 160 bytes
    H->>H: age = block.timestamp − o.ts ≤ maxOracleAge?
    H->>T: staticcall{gas: triggerGas} multiplier(zeroForOne, amount, sqrtP, o) — expect 32 bytes
    H->>H: m' = min(m, maxMultiplierWad); fee = clamp(baseFee·m', minFee, maxFee)
    H-->>PM: (selector, 0, fee | OVERRIDE_FEE_FLAG)
    PM->>PM: execute swap at fee
    PM->>H: afterSwap(delta)
    H->>K: call{gas: riskGas} recordSwap(SwapRecord) — expect 192 bytes
    H-->>H: emit SwapClassified; if HEDGE_NEEDED emit HedgeIntentRaised; if LEFT_RANGE emit OutOfRange; Alert if age > 1 s
    H-->>PM: (selector, 0)
```

Checks: after an up-move within W, an ETH buy (`zeroForOne == false`) pays k × base and an ETH sell pays base. The reverse holds after a down-move. `SwapClassified.flagged` matches. RiskState counters move by the swap's volume and fees.

## S4 Swap: fail-open paths

| Failure | Detected by | Fee | Event |
|---|---|---|---|
| Oracle has no code | `returndatasize() != 160` (call succeeds with 0 bytes) | base | `Alert(ORACLE_FAILED)`, reason `ORACLE_FAILED` |
| Oracle reverts / runs out of gas | `ok == false` | base | same |
| Oracle returns the wrong length | length check | base | same |
| Oracle price 0 or direction ∉ {−1,0,1} | post-decode validation | base | same |
| Oracle older than `maxOracleAge` | `block.timestamp − ts` | base | `Alert(ORACLE_STALE)`, reason `ORACLE_STALE` |
| Oracle older than `oracleAlertAge` but fresh enough | same | priced | `Alert(ORACLE_AGE)` |
| Trigger fails (any of the above) | `ok`/length | base | `Alert(TRIGGER_FAILED)`, reason `TRIGGER_FAILED` |
| Surcharge paused | `surchargePaused()` | base | reason `SURCHARGE_PAUSED` |
| RiskEngine fails | `ok`/length | unchanged | `Alert(RISK_FAILED)`; no hedge/range events this swap |
| Callee returns a huge payload (returnbomb) | `returndatasize()` checked before copying | base | as for the wrong length |

Checks: in every row the user's swap succeeds (I4 runs each row against `FailureModes`).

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
    HK->>R: report(HedgeReport{position, equity, funding, ts, nonce}, sig)
    R->>R: signature, nonce↑, ts monotonic, |Δequity|, |Δposition| within bounds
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
    LP->>V: requestRedeem(shares, receiver) → id (shares moved into vault custody)
    HK->>V: pendingShares() → USDC needed
    HK->>VN: reduce the hedge first
    HK->>S: reducePosition(usdcNeeded, params) (remove liquidity, swap ETH→USDC externally)
    HK->>V: processQueue(maxRequests)
    V->>V: FIFO: assets = previewRedeem(shares) at current NAV; stop at the first unpayable
    V->>S: payWithdrawal(vault, assets); reservedAssets += assets
    LP->>V: claim(id)
    V-->>LP: USDC (RedeemClaimed)
```

Checks: locked shares can't be transferred or redeemed twice. Requests are processed strictly in order. Claims pay exactly the processed amount. There is no cancellation. `reservedAssets` is excluded from `totalAssets()`.

## S10 Fallback pull / restore

```mermaid
sequenceDiagram
    participant M as Monitor
    participant G as GuardianC
    participant H as Hook
    participant S as Strategy
    M->>G: escalate(SURCHARGE_OFF_FALLBACK) (kept share < 50% or flagged markout < 0)
    G->>H: setSurchargePaused(true)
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

Checks: `pull()` reverts unless the fallback is active. A pull→restore round trip conserves value minus costs (E4). Pulled capital stays in the strategy; nothing goes to lending in v1.

## S11 Kill-switch escalation and guardian actions

| From → to | Trigger (Route v1 §5) | Applied by GuardianC |
|---|---|---|
| NORMAL → K_REDUCED | kept share of flagged volume < 75% for 2 weeks | `Hook.setMaxMultiplier(1.5e18)` |
| → SURCHARGE_OFF_FALLBACK | kept share < 50%, or flagged 60 s markout < 0 for 2 weeks | `Hook.setSurchargePaused(true)`; `Strategy.setFallbackActive(true)` |
| → DEPOSITS_PAUSED | rolling 30-day hedged P&L < 0 for 2 months | `Vault.setDepositsPaused(true)` |
| → EXIT | rolling 90-day hedged P&L < 0, CI excludes 0 | deposits paused; `Strategy.pull()`; withdrawals stay open |

Escalation: `escalate(to)` by GUARDIAN_ROLE or MONITOR_ROLE, upward only. De-escalation: `deescalate(to)` by the timelock, downward only. Checks: the guardian can't raise k, unpause or deactivate the fallback (F3).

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
