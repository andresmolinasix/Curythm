# lastMove spec (A2, off-chain)

Owner: lane A. Status: **normative**. §6 (gaps), §7 (threshold coupling) and the single record (§3, §10) are owner decisions of 2026-12-03. §10
records a finding about opposite-direction moves and points to a proposal (`design/changes/A2.md`), deferred to a
pre-registered research test. Sources: research `curated/c1_reference.py` (the reference series),
ARCHITECTURE §6, `design/changes/G1-oracle-typed-data.md` §2, BACKLOG A2.

The rule is implemented **once**, in `keepers/oracle_updater/reference.py` (G1), and shared by the updater (G1), the
replay (H1) and the monitor (G4). Nothing on chain checks it: the oracle (A1) validates only the record's structure,
and the trigger (B1) reads it. This document defines the rule, its edge cases and how the chain reads it. The vectors in
`test/fixtures/a2/lastmove_vectors.json` pin it down.

## 1. What lastMove is

The latest second whose Binance ETHUSDT 1 s log return exceeds `MOVE_BPS` = 5 bps in absolute value, recorded as
`(timestamp, direction, sizeBps)`. It measures **ETHUSDT**, not the reference price `ETHUSDT ÷ smoothed USDCUSDT`
(proposal 001).

## 2. Inputs and time

- Input: Binance ETHUSDT 1 s klines, the `close` of each bar (decimal string, 0.01 tick).
- Time: `ts = open_time_ms // 1000 + 1`, the **bar-close second**. A move observed in the bar `[t−1, t)` has
  timestamp `t`.
- The return of the bar at `ts` is taken against the previous bar's close. The first bar has no return.

## 3. The rule

**Normative: float64, bit for bit as c1** (G1 must reproduce c1 on the fixture days):

```
r       = np.log(close_ts / close_prev)        # float64 closes, float64 division, numpy log, as c1
move    = abs(r) > MOVE_BPS / 1e4              # strict; MOVE_BPS / 1e4 is the float 0.0005
if move:
    timestamp = ts
    direction = +1 if r > 0 else −1            # +1 = ETH up in USD terms
    sizeBps   = ceil(abs(r) * 1e4)             # float64 product, then ceiling
```

The latest move wins: each move overwrites the record, and a bar without a move leaves it unchanged. **Owner decision 2026-12-03:** the single record is final for v1; a per-direction record is deferred to a
pre-registered research test (`design/changes/A2.md`). Until the first
move, the record is empty. Research encodes empty as `last_move_ts = −1`, sign 0; on chain it is `(0, 0, 0)`, and A1
enforces `timestamp == 0 ⇔ direction == 0 ⇔ sizeBps == 0`.

**Exact definition** (for reasoning, not for computing): with real arithmetic, `r = ln(close_ts / close_prev)`, a move
iff `|r| > 5 × 10⁻⁴`, `sizeBps = ⌈|r| × 10⁴⌉`. Ceiling is what makes the on-chain test exact: for a whole number `m`,
`sizeBps > m ⇔ |r| > m bps` (floor would store 5 for a 5.3 bps move and fail `size > 5`).

## 4. Float64 versus exact

- **At `MOVE_BPS` = 5 the float rule equals the exact rule.** Checked over the first 200,000 floats above `0.0005`:
  every one gives `ceil(x × 1e4) ≥ 6`. Checked over every ETHUSDT 0.01 tick price from $1,000 to $5,000: the four
  ticks around each side of the threshold (3.2M pairs) are classified identically by float64 and by exact Decimal `ln`. On every vector in §9 the generator asserts float64 == exact (Decimal, 50
  digits).
- **Caveat, documented and not fixed:** the trigger's `moveBps` may be any whole `m` in [1, 50]. For
  `m ∈ {9, 17, 18, 34, 36, 39}` the first float above `m / 1e4` gives `ceil(x × 1e4) = m`, so in that 1-ulp band
  `sizeBps > m` is false although `|r| > m` bps. Real tick ratios would have to land within one ulp of the
  boundary (one ulp there is about 1e-19 to 1e-18). It matters only if `MOVE_BPS` = `moveBps` is set to one of those values (§7).
- **Which log.** c1 uses `np.log` on float64 arrays. A streaming implementation that calls `math.log` per bar may differ
  from numpy's vectorised log by one ulp on rare inputs. The bit-for-bit reproduction of c1 on the fixture days (G1
  acceptance) is the check. If it ever fails on a 1-ulp difference, numpy's result is the normative one.

## 5. Ranges, clamp and the on-chain encoding

| Field | On chain (A1, EIP-712) | Rule |
|---|---|---|
| `timestamp` | `uint40` | bar-close second; ≤ the update's timestamp; never earlier than the stored one (A1) |
| `direction` | `int8` ∈ {−1, 0, 1} | 0 only for the empty record |
| `sizeBps` | `uint16` | `ceil(|r| × 1e4)`, **clamped to 65,535** |

**Clamp (owner, 2026-12-03, A2 Q6):** a one-second return above 655.35% (ln) is clamped to `sizeBps` = 65,535 with
the true direction, and the updater raises an alert. The updater does not refuse to push: refusing would drop the price
and the signal at the worst moment. Clamping keeps the trigger's decision exact, because `moveBps ≤ 50 < 65,535`.

## 6. Gaps in the 1 s grid (owner decision 2026-12-03)

c1 asserts a complete, aligned 1 s grid. Live data can miss seconds.

**Rule (a):** the return of the first bar after a gap is taken against the previous bar **received**. If it exceeds
`MOVE_BPS`, it is a move with that bar's timestamp, although it spans `k + 1` seconds for `k` missing seconds. This is
what G1's `reference.py` does. The price did move by that much within ≤ k + 1 s, and missing a real move is the costlier
error.

- The updater counts gaps (number of runs and missing seconds) and reports them to the monitor (G4).
- **A gap longer than 60 s is a feed outage:** the updater raises it to G4 as such. G4 treats it with the oracle-staleness
  alerts and kill criteria. The rule above still applies to the first bar after the outage.
- Measured (`test/reference/lastmove_day_stats.py`): **no gaps at all** on either fixture day (86,400 bars each), and
  none in the 90 daily files from 2026-09-03 to 2026-12-01 (Binance emits a bar every second, with or without trades).
  So the length distribution is empty: 0 runs of 1 s, 2–5 s, 6–60 s or > 60 s.
- Vectors: `gap_move` (a move across 3 missing seconds) and `gap_no_move` (10 missing seconds, sub-threshold return).

## 7. Updater threshold equals trigger `moveBps` (owner decision 2026-12-03)

The updater records only moves above its own `MOVE_BPS`, and the trigger surcharges when `sizeBps > moveBps`. If the two
differed:
- `moveBps < MOVE_BPS`: the trigger would never see moves in `(moveBps, MOVE_BPS]`.
- `moveBps > MOVE_BPS`: a later small move would overwrite a larger qualifying one inside W.

**Rule (a):** the updater's `MOVE_BPS` must always equal the trigger's `moveBps`, and they are changed together.
- The deploy and parameter-change scripts (I2) assert equality.
- The G4 monitor alerts on a mismatch.
- The trigger's range stays [1, 50] (ARCHITECTURE §12). The default is 5 on both sides.

With a different `MOVE_BPS`, the vectors and §4 apply with that value. The 1-ulp caveat of §4 then matters for
`m ∈ {9, 17, 18, 34, 36, 39}`.

## 8. How the chain uses it

- **Push timing (ARCHITECTURE §6):** a new move is pushed as a *signal* update in the same second (same block before
  the swaps, ideally). *Deviation* (> 10 bps price change) and *heartbeat* (300 s) updates carry the stored lastMove
  unchanged. A1 rejects a lastMove with the stored timestamp but different direction or size, so a carried record
  can't be rewritten.
- **Oracle (A1):** `read()` returns the record full-width (`LastMove{uint256, int256, uint256}`). No consistency check
  against prices: the move is on ETHUSDT while the stored price is the reference, and pushes are not 1 s apart.
- **Trigger (B1, `TimeWindowTrigger`):** it surcharges (`k`) when all of the following hold, and otherwise returns 1×:
  - `timestamp ≠ 0`;
  - `sizeBps > moveBps` (strict);
  - `block.timestamp − timestamp ≤ W` (inclusive; a future timestamp counts as age 0);
  - the swap trades in the move's direction: after an up-move, ETH buys (`zeroForOne == false`); after a down-move,
    ETH sells (`zeroForOne == true`).
  The trigger judges `lastMove` by its own age, whatever the price's age.

## 9. Consistency checks and vectors

| Where | What | Owner |
|---|---|---|
| G1 replay | Pushed `lastMove` equals the c1 series on the fixture days, bit for bit | G1 |
| H1 replay fixtures | Oracle-update events carry the same `lastMove` as `reference.py` | H1 |
| G4 monitor | Recomputes `lastMove` from Binance 1 s data and alerts on disagreement with the oracle; alerts on gaps and on feed outages > 60 s (§6), and on a `MOVE_BPS` / `moveBps` mismatch (§7) | G4 |
| Vectors | `test/fixtures/a2/lastmove_vectors.json`: 15 vectors, 57 bars | A2; G1, H1 and G4 consume them in their own tests |
| On chain | `test/unit/LastMoveSpec.t.sol`: every vector bar pushed through A1 and read by B1 at ages 0, W and W + 1, for both swap directions | A2 |

The vectors are generated by `python -I test/reference/gen_lastmove_vectors.py test/fixtures/a2/lastmove_vectors.json`.
For every bar, the generator computes the normative float64 rule and the exact Decimal rule and asserts that they agree.

| Vector | Covers |
|---|---|
| `no_move`, `first_bar` | Empty record; first bar has no return; sub-threshold moves |
| `threshold_{up,down}_{1000.00,3000.00,9999.99}` | The last tick inside and the first tick outside ±5 bps at three price levels (size 6 at the first move) |
| `ceil_sizes` | 9.995 → 10, 10.018 → 11, 49.875 → 50, 50.221 → 51 |
| `latest_wins` | A later small move overwrites an earlier larger one; sub-threshold bars keep the record |
| `direction_flips` | Direction follows the latest move |
| `crash` | −2% and −1% seconds (203, 101) |
| `clamp` | 69,078 → 65,535 with the true direction, both ways (§5) |
| `gap_move`, `gap_no_move` | Gap rule (a): the return across missing seconds counts (§6) |

Each bar gives `ts` (a jump > 1 s is a gap), `close`, `returnBps` (rounded, for reading only), `move`, and the expected `lastMove` after the
bar. Clamped bars also carry `clampedFrom`.

## 10. Opposite-direction moves within W (finding; proposal not adopted)

With one record, a move followed within W by an opposite-direction move loses its direction while still within W: the
record flips, and swaps in the first direction are no longer surcharged. Measured with
`test/reference/lastmove_day_stats.py` (MOVE_BPS 5, W 12):

| Data | Moves | Overwritten by an opposite move within W |
|---|---:|---:|
| 2026-11-21 (high vol) | 1,551 | 540 (34.8%) |
| 2026-09-22 (median vol) | 174 | 4 (2.3%) |
| 90 days, 2026-09-03 → 2026-12-01 | 28,756 | 6,915 (24.0%; per day median 16.8%, max 42.0%) |

**The research behaves the same way.** c1 stores only the latest move, and the Step 6 walk-forward flags
(`c12_step6_panel.py`, `prim_W{w}_L{lag}`) and the swap markouts (`c2_swaps.py`) use that single record. So the
backtested edge already includes these flips, and the v1 contracts implement exactly what was tested.

Because the share is far above 1%, a per-direction record was proposed in `design/changes/A2.md`. **Owner decision
2026-12-03:** v1 keeps the single record. The per-direction flag `prim2_W12_L0` gets a pre-registered Step 6 test, and
it is adopted only if its extra flagged swaps have LP markouts (12 / 60 / 300 s) at least as negative as the currently
surcharged ones and the modeled net gain after a 10–25% elasticity haircut is positive.
