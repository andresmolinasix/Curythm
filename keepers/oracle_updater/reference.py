"""ETH/USDC reference price and last-move record (proposal 001): the one definition in this repo.

Both the oracle updater (G1) and the replay exporter (H1) import this module; do not re-implement the rule elsewhere.

Rule (research ``curated/c1_reference.py``, approved in proposal 001):

* Time convention: a Binance 1 s kline that opens at ``open_time`` is observed at ``ts = open_time_s + 1`` (the second
  the bar closes). The reference at time t is the value at the latest ``ts <= t`` (no look-ahead).
* ``U(ts)`` = median of the last ``WINDOW`` (60) USDCUSDT 1 s closes, fewer while the series warms up
  (pandas ``rolling(60, min_periods=1).median()``).
* ``pref(ts) = ETHUSDT_close(ts) / U(ts)``: USDC per ETH.
* A "move" is a second whose ETHUSDT 1 s log return ``r = ln(close_ts / close_prev)`` satisfies ``|r| > MOVE_BPS``
  (5 bps, strict). ``lastMove`` is the latest move: ``timestamp = ts``, ``direction = sign(r)`` (+1 = ETH up in USD
  terms), ``sizeBps = ceil(|r| * 1e4)`` (so that ``sizeBps > m`` ⇔ ``|r| > m`` bps for a
  whole-number ``m``; review checklist §2), **clamped to 65,535** (``uint16``) with the true direction and an alert
  (``design/lastmove_spec.md`` §5: the updater never refuses to push). The move is measured on ETHUSDT, not on ``pref``.

On-chain encoding (``IPriceOracle``; pool token0 = ETH 18 dec, token1 = USDC 6 dec):

* ``price`` = pref scaled 1e18, computed exactly from the decimal closes and rounded half-up.
* ``sqrtPriceX96 = isqrt(price * 1e6 / 1e36 * 2**192)``, floor, in integers.

Two implementations share these definitions and are tested equal: ``ReferenceState`` (streaming, one bar at a time,
what the updater runs live and in replay) and ``reference_frame`` (vectorised, for exporters and analysis).
"""

from __future__ import annotations

import bisect
import logging
import math
from collections import deque
from dataclasses import dataclass
from decimal import Decimal

WINDOW = 60  # USDCUSDT median window, in 1 s samples (proposal 001: 1 min)
MOVE_BPS = 5.0  # a "CEX move" is |1 s ETHUSDT log return| > 5 bps (strict)
MOVE_THRESHOLD = MOVE_BPS / 1e4  # same float the research compares against
MAX_SIZE_BPS = 2**16 - 1  # LastMove.sizeBps is uint16 on chain (lastmove_spec §5)

log = logging.getLogger(__name__)


def size_bps(abs_r: float) -> tuple[int, int | None]:
    """``(sizeBps, clampedFrom)``: ``ceil(|r| × 1e4)`` clamped to 65,535. ``clampedFrom`` is the unclamped value when
    the clamp applied, else None. The trigger's decision is unchanged because ``moveBps ≤ 50 < 65,535``."""
    raw = int(math.ceil(abs_r * 1e4))
    return (MAX_SIZE_BPS, raw) if raw > MAX_SIZE_BPS else (raw, None)

PRICE_SCALE = 10**18
CLOSE_DECIMALS = 8  # Binance spot klines carry 8 decimals
_CLOSE_SCALE = 10**CLOSE_DECIMALS
_Q192 = 2**192
# price_raw = price / 1e18 * 1e6 / 1e18 (USDC raw per ETH wei) = price / 1e30
_RAW_DIVISOR = 10**30


def parse_close(s: str | Decimal) -> int:
    """Exact Binance close (decimal string) → integer scaled 1e8. Raises if it has more than 8 decimals."""
    d = Decimal(s) * _CLOSE_SCALE
    i = int(d)
    if d != i:
        raise ValueError(f"close {s!r} has more than {CLOSE_DECIMALS} decimals")
    return i


def price_wad(eth_e8: int, u_num_e8: int, u_den: int) -> int:
    """pref × 1e18, rounded half-up, from ETHUSDT (1e8) and U = u_num_e8 / u_den (1e8)."""
    num = eth_e8 * u_den * PRICE_SCALE
    q, r = divmod(num, u_num_e8)
    return q + (1 if 2 * r >= u_num_e8 else 0)


def sqrt_price_x96(price: int) -> int:
    """sqrtPriceX96 in pool orientation (token0 = ETH 18 dec, token1 = USDC 6 dec) for a 1e18-scaled price."""
    if price <= 0:
        raise ValueError("price must be positive")
    return math.isqrt(price * _Q192 // _RAW_DIVISOR)


def price_from_sqrt(sqrt_x96: int) -> int:
    """Inverse of ``sqrt_price_x96`` (floor), as the oracle recomputes it for the 1 bp consistency check."""
    return sqrt_x96 * sqrt_x96 * _RAW_DIVISOR // _Q192


@dataclass(frozen=True)
class LastMove:
    timestamp: int = 0  # ts of the move second; 0 = none recorded
    direction: int = 0  # +1 up, -1 down, 0 none
    size_bps: int = 0  # ceil(|r| × 1e4), clamped to MAX_SIZE_BPS


@dataclass(frozen=True)
class Observation:
    """Reference state after one aligned 1 s bar."""

    ts: int
    eth: float  # ETHUSDT close
    u: float  # smoothed USDCUSDT (median)
    pref: float  # eth / u (float, matches the research series)
    price: int  # pref × 1e18, exact
    sqrt_price_x96: int
    last_move: LastMove
    is_move: bool  # this second is itself a move
    clamped_from: int | None = None  # unclamped sizeBps when this second's move was clamped (alert)


class ReferenceState:
    """Streaming reference: feed aligned (ts, ETHUSDT close, USDCUSDT close) bars in time order.

    A missing second is not filled: the median window counts samples, and the 1 s return is taken against the
    previous bar received (the research asserts a complete grid; ``gaps`` counts the seconds skipped).
    """

    def __init__(self, window: int = WINDOW, move_threshold: float = MOVE_THRESHOLD):
        self.window = window
        self.move_threshold = move_threshold
        self._fifo: deque[int] = deque()
        self._sorted: list[int] = []
        self._prev_ts: int | None = None
        self._prev_eth: float | None = None
        self.last_move = LastMove()
        self.gaps = 0
        self.clamped = 0  # alert count: moves whose sizeBps was clamped to MAX_SIZE_BPS

    def _median_e8(self) -> tuple[int, int]:
        """(numerator 1e8, denominator) of the window median, exact."""
        s, n = self._sorted, len(self._sorted)
        if n % 2:
            return s[n // 2], 1
        return s[n // 2 - 1] + s[n // 2], 2

    def update(self, ts: int, eth_close: str, usdc_close: str) -> Observation:
        if self._prev_ts is not None:
            if ts <= self._prev_ts:
                raise ValueError(f"non-increasing ts {ts} after {self._prev_ts}")
            self.gaps += ts - self._prev_ts - 1
        u_e8 = parse_close(usdc_close)
        eth_e8 = parse_close(eth_close)
        self._fifo.append(u_e8)
        bisect.insort(self._sorted, u_e8)
        if len(self._fifo) > self.window:
            old = self._fifo.popleft()
            del self._sorted[bisect.bisect_left(self._sorted, old)]
        num, den = self._median_e8()

        eth = float(eth_close)
        # Float median as pandas computes it: the middle float, or the mean of the two middle floats. int / int is
        # correctly rounded, so s[i] / 1e8 equals float() of the decimal close string.
        s, n = self._sorted, len(self._sorted)
        if n % 2:
            u = s[n // 2] / _CLOSE_SCALE
        else:
            u = (s[n // 2 - 1] / _CLOSE_SCALE + s[n // 2] / _CLOSE_SCALE) / 2

        is_move, clamped_from = False, None
        if self._prev_eth is not None:
            r = math.log(eth / self._prev_eth)
            if abs(r) > self.move_threshold:
                is_move = True
                size, clamped_from = size_bps(abs(r))
                if clamped_from is not None:
                    self.clamped += 1
                    log.warning("ALERT lastMove sizeBps clamped: ts=%d ceil|r|=%d bps -> %d", ts, clamped_from, size)
                self.last_move = LastMove(ts, 1 if r > 0 else -1, size)
        self._prev_ts, self._prev_eth = ts, eth

        price = price_wad(eth_e8, num, den)
        return Observation(ts, eth, u, eth / u, price, sqrt_price_x96(price), self.last_move, is_move, clamped_from)


def reference_frame(ts, eth, usdc, window: int = WINDOW, move_threshold: float = MOVE_THRESHOLD):
    """Vectorised reference over aligned arrays (float closes). Returns a DataFrame with the research columns
    ``ts, eth, u, pref, last_move_ts, last_move_sign`` plus ``last_move_size_bps`` (clamped like ``size_bps``). ``last_move_ts = -1`` and sign 0
    before the first move, as in the research output."""
    import numpy as np
    import pandas as pd

    ts = np.asarray(ts, dtype="int64")
    eth = np.asarray(eth, dtype="float64")
    u = pd.Series(np.asarray(usdc, dtype="float64")).rolling(window, min_periods=1).median().values
    r = np.zeros(len(eth))
    r[1:] = np.log(eth[1:] / eth[:-1])
    mv = np.abs(r) > move_threshold
    idx = np.maximum.accumulate(np.where(mv, np.arange(len(r)), -1))
    has = idx >= 0
    j = np.clip(idx, 0, None)
    return pd.DataFrame(
        {
            "ts": ts,
            "eth": eth,
            "u": u,
            "pref": eth / u,
            "last_move_ts": np.where(has, ts[j], -1),
            "last_move_sign": np.where(has, np.sign(r[j]), 0).astype("int8"),
            "last_move_size_bps": np.where(has, np.minimum(np.ceil(np.abs(r[j]) * 1e4), MAX_SIZE_BPS), 0).astype("int64"),
        }
    )
