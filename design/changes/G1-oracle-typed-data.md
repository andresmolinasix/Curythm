# G1 — oracle typed data, last-move rule and push rule (proposal, not a blocker)

> **ACCEPTED by the owner, 2026-12-03 (integrator copy on `main`, from lane G commit 692134b).** §1 (typed data) and
> §2 (last-move rule, drop A2's on-chain check, with `sizeBps` = **ceil**) are adopted as written. §3's open options are
> **decided** in ARCHITECTURE v1.5: option (b) (trigger uses `lastMove` within W; price and NAV staleness 360 s),
> a price-only deviation push at 10 bps, `maxChangeBps` = 150 with a recovery path (A1), and a deposit/withdraw haircut
> equal to the deviation band. **This file on `main` is the only copy:** lane G edits it here (after rebasing onto
> `main`) to record the §3 decisions. There is no parallel version on the lane branch.

Status: **proposal** from Lane G (G1), for the integrator and Lane A (A1, A2, A3). No file in `src/interfaces/` changes:
the frozen ABI (`PriceUpdate`, `OracleState`, `LastMove`, all full-width) stays as it is. This note fixes what the frozen
interface leaves open (the EIP-712 encoding), proposes dropping one A2 check, and records the owner's new push rule
together with the parameters it conflicts with.

## 1. EIP-712 typed data (for A1)

| | |
|---|---|
| Domain | `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)` with `name = "CuratedPriceOracle"`, `version = "1"` |
| Primary type | `PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)` |
| Nested type | `LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)` |
| Typehash string | `PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)` |
| Replay protection | strictly increasing `timestamp` (already `PriceOracle__NonMonotonicTimestamp`); the domain binds chain and contract. No nonce. |

**Why narrow types.** They match the packed storage A1 needs to meet `read() ≤ 6k` (BACKLOG A1): two slots,
`slot0 = price uint128 | timestamp uint40 | lastMove.timestamp uint40 | direction int8 | sizeBps uint16` (232 bits) and
`slot1 = sqrtPriceX96 uint160`. Signers then commit to exactly the values that will be stored: nothing is truncated
after verification.

**Compatibility with the frozen ABI.** EIP-712 encodes every atomic value as one 32-byte word (`int8 −1` is sign-extended
like `int256 −1`). So, for in-range values, `abi.encode(TYPEHASH, u.price, …)` over the full-width calldata fields
produces the same struct hash as the narrow types. A1 must **range-check before hashing**:
`0 < price ≤ type(uint128).max`, `0 < sqrtPriceX96 ≤ type(uint160).max`, `timestamp ≤ type(uint40).max`,
`lastMove.timestamp ≤ type(uint40).max`, `direction ∈ {−1, 0, 1}`, `sizeBps ≤ type(uint16).max`, and
`lastMove.timestamp == 0 ⇔ direction == 0`. Out-of-range values revert with the existing `InvalidPrice` /
`InvalidLastMove` errors.

**Signatures.** 65-byte `r ‖ s ‖ v` signatures over the digest, sorted by recovered signer address ascending, so the
existing `SignersNotSorted` / `DuplicateSigner` checks work in one pass.

**How G1 uses it.** Live mode signs whatever `oracle.hashUpdate(u)` returns, so a different A1 encoding would still be
signed correctly. The updater also computes the digest locally (`keepers/oracle_updater/typed_data.py`) and fails if
the two differ. Tests:
- `keepers/tests/test_anvil.py`: the local digest equals the on-chain `hashUpdate`.
- `test/keepers/OracleTypedData.t.sol`: in Forge, signatures produced by Python verify on-chain.

Both run against a **test-only model** of this proposal: `test/keepers/OracleTypedDataModel.sol`. That model is not A1
and A1 owns the real contract. Once A1 lands, I2 should point these two tests at A1.

**Affected:** A1 (implements), A3 (gas), G1 (signs), H2/H3 (push signed payloads). **Alternatives:**
- Full-width EIP-712 types (`uint256`/`int256`). Simpler hashing, but signers would sign values that the packed storage
  then truncates, or A1 needs the same range checks anyway.
- Adding a nonce. Redundant with strictly increasing timestamps.

## 2. Last-move rule; drop A2's on-chain consistency check (for A2)

The rule, unchanged from the research (`curated/c1_reference.py`):
- `lastMove` is the latest second whose **ETHUSDT** 1 s log return satisfies |r| > 5 bps (strict).
- `direction = sign(r)`: +1 means ETH went up in USD terms.
- `sizeBps = ceil(|r| × 1e4)`, so that `sizeBps > moveBps` ⇔ |r| > moveBps for a whole-number `moveBps`
  (review checklist §2). With floor, a 5.3 bps move would store 5 and fail an on-chain `size > moveBps` test.
- `timestamp` is the bar-close second.

BACKLOG A2 asks for "on-chain validation of sign/size consistency with consecutive prices". **Proposal: drop it** and
keep only the structural checks already in the interface (direction ∈ {−1, 0, 1}, not newer than the update, never
going back in time). Reasons:
- The move is measured on ETHUSDT, while the stored price is the reference ETHUSDT ÷ U.
- With the new push rule (§3), consecutive pushes are not 1 s apart, so consecutive stored prices say nothing about a
  1 s return.

Instead, check consistency off-chain:
- **In replay:** G1 tests compare every pushed `lastMove` with the research series.
- **In the monitor (G4):** recompute `lastMove` from Binance data and alert on disagreement.

## 3. Push rule and staleness: owner decisions 2026-12-03 (ARCHITECTURE v1.5 §5, §6, §9, §12)

**Push rule** (`keepers/oracle_updater/policy.py`). No 1 s pushes. The updater pushes on these events, in this
priority order:

| Reason | When | What changes on-chain |
|---|---|---|
| `first` | nothing pushed yet | everything |
| `signal` | a new > moveBps (5 bps) 1 s ETHUSDT move, pushed in the same second | price, `sqrtPriceX96`, `lastMove` |
| `deviation` | \|p − last pushed price\| > 10 bps (configurable) | price, `sqrtPriceX96`; `lastMove` carried unchanged |
| `fresh` | optional, **off by default**: every second while `lastMove` is younger than W | price, `sqrtPriceX96` |
| `heartbeat` | 300 s since the last push (owner range 5–10 min) | price, `sqrtPriceX96` |

**Decisions.**
1. **Option (b).** The trigger uses `lastMove` whenever `block.timestamp − lastMove.timestamp ≤ W`, whatever the price's
   age. The signal must still land within the second, which the `signal` push guarantees.
2. **Price staleness** `maxOracleAge` = **360 s** (300 s heartbeat + 60 s slack); older → base fee. `oracleAlertAge` =
   **330 s**, between the heartbeat and the hard limit, so a normal heartbeat delay doesn't alert.
3. **NAV staleness** = 360 s (= `maxOracleAge`). Deposits and withdrawals are rejected when the oracle is older.
4. **Haircut** h = the deviation band (10 bps). Deposits are priced at NAV·(1 + h); withdrawals and queued
   redemptions at NAV·(1 − h). The difference stays in the vault, so a price that is stale but within the band can't
   be arbitraged against the vault.
5. **`maxChangeBps` = 150** against the last stored price.

**`maxChangeBps` must not freeze the oracle after a real crash.** If the market moves more than the bound between two
accepted updates, every honest update after that is rejected. The price then goes stale (base fee, NAV frozen) until
governance acts. Recovery is A1's to implement. Two candidates:
- (i) **Time-scaled bound:** `maxChangeBps(Δt)` grows with the time since the last stored update.
- (ii) **Full-quorum override:** an update signed by all M signers bypasses the bound.

(i) needs no extra signer coordination. (ii) makes no assumption about how fast markets move, but needs all M signers
online during the stress event.

**Data** (fixture days, final push rule: signal + deviation 10 bps + heartbeat 300 s; `python -m
keepers.oracle_updater.cost day`, one streamed process per day):

| | 2026-09-22 (median vol) | 2026-11-21 (high vol) |
|---|---:|---:|
| Pushes/day: signal / deviation / heartbeat (+1 first) | 174 / 460 / 90 → **725** | 1,551 / 797 / 70 → **2,419** |
| Largest \|Δprice\| between consecutive pushes | 25.7 bps | 45.6 bps |
| Largest 1 s / 10 s move of the reference | 20.4 / 23.6 bps | 45.8 / 135.4 bps |
| A1 bound 150 bps + 5 bps/s since last accepted push: rejected updates | **0** (max use 0.11 of the bound) | **0** (max use 0.29 of the bound) |
| Cost/day, quorum 2 (p50 / p90 priority) | $0.51 / $1.56 | $1.70 / $5.20 |

- Before the deviation push (signal + heartbeat only), the largest gap was 61.8 bps (high day) and 53.8 bps (median day).
- With the deviation push, the gap is at most 10 bps plus one second's move; the high day's 45.6 bps is a single 1 s
  jump, pushed as a signal. `test_ci_fixture.py::test_deviation_bounds_gap_between_pushes` checks this bound on the
  CI hour.
- The time-scaled bound never came close to rejecting an honest update on either day. The fixed 150 bps would only be
  hit after a 1 s jump of more than about 140 bps, or after an outage; the 5 bps/s term then reopens the oracle within
  seconds of the next push.

**Cost assumptions:** ~60.4k gas per push (quorum 2, measured on the test-only model; provisional until A1/A3 measure
the real oracle). Base fee snapshot from 2026-12-03 17:21 UTC; ETH at $1,662. For comparison, pushing every second
costs $60.57 / $185.70 per day. Submission latency and A1's 60 s max-age check are measured in I2.

**Superseded:** the original conflicts listed here (1 s freshness, 2 s `maxOracleAge`, NAV staleness, `maxChangeBps`,
T3 ordering) are resolved by the decisions above. T3 still applies to the `signal` push: it should land before swaps in
the same block (priority fee; several relayers at I2).
