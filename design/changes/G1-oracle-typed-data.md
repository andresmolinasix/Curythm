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

## 3. Push rule (owner decision 2026-12-03) and what it conflicts with

New rule: **push only when the backtested signal fires**, i.e. on a new > 5 bps 1 s ETHUSDT move, **plus a heartbeat
every 5–10 min**; no 1 s pushes. Implemented in `keepers/oracle_updater/policy.py`. The default heartbeat is 300 s,
and the optional `keep_fresh_s` variant is described below.

Measured on the two fixture days (methods and numbers in `keepers/README.md` §"Push rule: cost on the fixture days"):

| Day (rule) | > 5 bps moves | Pushes, hb 300 s | Pushes, hb 600 s | Pushes, + keep-fresh 12 s, hb 300 s | Every second |
|---|---:|---:|---:|---:|---:|
| 2026-11-21 (highest vol of 90 d) | 1,551 | 1,715 | 1,613 | 9,599 | 86,400 |
| 2026-09-22 (median vol) | 174 | 397 | 262 | 2,239 | 86,400 |

Gas per push is about 60k at quorum 2 (model contract). Cost per day on Base at quorum 2 (snapshot 2026-12-03,
p50 / p90 priority fee): $1.20 / $3.69 on the high day and $0.28 / $0.85 on the median day for signal + 300 s
heartbeat. Pushing every second costs $60.57 / $185.70.

This rule conflicts with these documents (the integrator owns them; G1 does not change them):

1. **ARCHITECTURE §6**: "Freshness ≤ 1 s … pushed every second" and "≈ 86,400 updates/day".
2. **`maxOracleAge` = 2 s hard (§12) and the hook's stale → base fee (§5, D3).** With signal-only pushes, the oracle is
   older than 2 s for most of every 12 s window W after a move, so the hook charges the base fee and the surcharge
   applies only within about 2 s of each move. Research: oracle 2 s late keeps $6.24 of the $8.55 per $10K/day, and
   the edge decays with lateness. Options:
   - (a) keep the 2 s rule and push every second while a move is within W (`keep_fresh_s = 12`; its push count is in the table);
   - (b) let the trigger use `lastMove` whenever `block.timestamp − lastMove.timestamp ≤ W`, and judge price staleness
     against the heartbeat (`maxOracleAge` ≈ heartbeat + slack);
   - (c) accept the loss.

   (b) is an interface-level change in D3/B1 semantics and needs an owner decision.
3. **NAV and deposit/withdraw guards (§9; threat T1: `StrategyManager__OracleStale`).** Deposits and withdrawals revert
   while the oracle is stale. A 5–10 min heartbeat makes the oracle stale most of the time, unless the staleness bound for
   NAV becomes the heartbeat. The pool-vs-oracle deviation guard then compares against a price up to 10 min old.
4. **`maxChangeBps`** (bound against the previous *stored* price). Between heartbeats the price moves further than in 1 s.
   The README reports the largest |Δprice| between consecutive pushes on each fixture day, so the bound can be set
   without rejecting honest heartbeats: 61.8 bps on the high day, so `maxChangeBps` ≥ 150 bps is suggested.
5. **Threat T3 (ordering race).** Fewer pushes make each push the only fresh one, so ordering it before swaps in the same
   block matters more (priority fee; see the per-push cost at a higher priority fee in the README).
