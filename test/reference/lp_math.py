"""Reference math for concentrated-liquidity LP positions (README §2–§5).

Conventions (README §2):
  * P is always USDC per ETH (numeraire per risky asset), decimal-adjusted.
  * L is in human units, i.e. sqrt(ETH * USDC). A raw on-chain liquidity for an
    ETH(18)/USDC(6) pool converts with L_human = L_raw / 10**((18 + 6) / 2).
  * Greeks are from the LP's point of view: Delta >= 0, Gamma <= 0.
  * Rates (LVR, fees) are per year unless the function name says otherwise.
"""
from __future__ import annotations

import math
from bisect import bisect_right
from typing import Iterable, Mapping, Sequence

Q96 = 2 ** 96
TICK_BASE = 1.0001
SECONDS_PER_YEAR = 365 * 86400
DAYS_PER_YEAR = 365


# --------------------------------------------------------------------------- tick / price
def tick_to_price(tick: float, dec0: int = 18, dec1: int = 6, token0_is_risky: bool = True) -> float:
    """Tick -> P (USDC per ETH).

    P_raw = 1.0001**tick is token1-raw per token0-raw. P_human = P_raw * 10**(dec0 - dec1)
    is token1 per token0. If token0 is the numeraire (e.g. USDC/WETH pools) invert it.
    """
    p = TICK_BASE ** tick * 10 ** (dec0 - dec1)
    return p if token0_is_risky else 1.0 / p


def price_to_tick(price: float, dec0: int = 18, dec1: int = 6, token0_is_risky: bool = True,
                  exact: bool = False) -> float:
    """P (USDC per ETH) -> tick (floored to an int unless exact=True)."""
    p = price if token0_is_risky else 1.0 / price
    t = math.log(p / 10 ** (dec0 - dec1)) / math.log(TICK_BASE)
    return t if exact else math.floor(t + 1e-9)


def sqrtpx96_to_price(sqrt_price_x96, dec0: int = 18, dec1: int = 6,
                      token0_is_risky: bool = True) -> float:
    """sqrtPriceX96 -> P (USDC per ETH). Accepts int or decimal string."""
    s = int(sqrt_price_x96) / Q96
    p = s * s * 10 ** (dec0 - dec1)
    return p if token0_is_risky else 1.0 / p


def price_to_sqrtpx96(price: float, dec0: int = 18, dec1: int = 6, token0_is_risky: bool = True) -> int:
    p = price if token0_is_risky else 1.0 / price
    return int(math.sqrt(p / 10 ** (dec0 - dec1)) * Q96)


def liquidity_raw_to_human(l_raw, dec0: int = 18, dec1: int = 6) -> float:
    return int(l_raw) / 10 ** ((dec0 + dec1) / 2)


# --------------------------------------------------------------------------- single position
def amounts(L: float, P: float, Pa: float, Pb: float) -> tuple[float, float]:
    """(x ETH, y USDC) held by a position (README §3.1)."""
    if P <= Pa:
        return L * (1 / math.sqrt(Pa) - 1 / math.sqrt(Pb)), 0.0
    if P >= Pb:
        return 0.0, L * (math.sqrt(Pb) - math.sqrt(Pa))
    return L * (1 / math.sqrt(P) - 1 / math.sqrt(Pb)), L * (math.sqrt(P) - math.sqrt(Pa))


def value(L: float, P: float, Pa: float, Pb: float) -> float:
    x, y = amounts(L, P, Pa, Pb)
    return x * P + y


def x_max(L: float, Pa: float, Pb: float) -> float:
    return L * (1 / math.sqrt(Pa) - 1 / math.sqrt(Pb))


def liquidity_from_value(V0: float, P0: float, Pa: float, Pb: float) -> float:
    """L for an in-range deposit of V0 USDC at P0 (README §3.1)."""
    if not Pa < P0 < Pb:
        raise ValueError("liquidity_from_value expects an in-range deposit")
    return V0 / (2 * math.sqrt(P0) - math.sqrt(Pa) - P0 / math.sqrt(Pb))


def delta(L: float, P: float, Pa: float, Pb: float) -> float:
    """Δ = ∂V/∂P = x (ETH)."""
    return amounts(L, P, Pa, Pb)[0]


def gamma(L: float, P: float, Pa: float | None = None, Pb: float | None = None) -> float:
    """Γ = −L / (2 P^{3/2}) in range, 0 outside. Pa/Pb None → treat as in range."""
    if Pa is not None and Pb is not None and not (Pa < P < Pb):
        return 0.0
    return -L / (2 * P ** 1.5)


def cash_gamma(L: float, P: float, Pa: float | None = None, Pb: float | None = None) -> float:
    """Γ·P² = −L√P/2."""
    return gamma(L, P, Pa, Pb) * P * P


# --------------------------------------------------------------------------- income / cost
def lvr_rate(sigma: float, L: float, P: float) -> float:
    """Frictionless LVR bound ℓ = σ² L √P / 4 (USDC per year, in range)."""
    return sigma * sigma * L * math.sqrt(P) / 4


def sigma_fee(fees_per_year: float, L: float, P: float) -> float:
    """Fee-implied volatility σ_fee = √(4 F / (L √P)) (README §5.3)."""
    return math.sqrt(4 * fees_per_year / (L * math.sqrt(P)))


def sigma_fee_full_range(fee_apr: float) -> float:
    """Full-range shortcut σ_fee = √(8 · feeAPR)."""
    return math.sqrt(8 * fee_apr)


def sigma_fee_dynamic(sigma_fee_1: float, f_total_k: float, f_total_1: float) -> float:
    """README §8.6: σ_fee(k) = σ_fee(1) · √(F_total(k)/F_total(1))."""
    return sigma_fee_1 * math.sqrt(f_total_k / f_total_1)


# --------------------------------------------------------------------------- book (tick map)
Position = tuple[float, float, float]   # (L, Pa, Pb)


def liquidity_net_from_positions(positions: Iterable[Position]) -> dict[float, float]:
    """liquidityNet map keyed by price boundary: +L at Pa, −L at Pb (README §4)."""
    net: dict[float, float] = {}
    for L, Pa, Pb in positions:
        net[Pa] = net.get(Pa, 0.0) + L
        net[Pb] = net.get(Pb, 0.0) - L
    return net


def liquidity_net_from_ticks(tick_net: Mapping[int, float], dec0: int = 18, dec1: int = 6,
                             token0_is_risky: bool = True) -> dict[float, float]:
    """Convert an on-chain {tick: liquidityNet} map to {price: liquidityNet}.

    If token0 is the numeraire the price axis is reversed, so the sign flips.
    """
    sign = 1.0 if token0_is_risky else -1.0
    return {tick_to_price(t, dec0, dec1, token0_is_risky): sign * v for t, v in tick_net.items()}


def _segments(net: Mapping[float, float]) -> list[tuple[float, float, float]]:
    """[(p_k, p_{k+1}, L_k)] — the step function L(P) from a liquidityNet map."""
    bounds = sorted(net)
    segs, run = [], 0.0
    for lo, hi in zip(bounds[:-1], bounds[1:]):
        run += net[lo]
        if abs(run) > 1e-12:
            segs.append((lo, hi, run))
    return segs


def l_active(net: Mapping[float, float], P: float) -> float:
    """Running sum of liquidityNet for boundaries ≤ P (half-open [Pa, Pb))."""
    bounds = sorted(net)
    i = bisect_right(bounds, P)
    return sum(net[b] for b in bounds[:i])


def gamma_book(net: Mapping[float, float], P: float) -> float:
    return -l_active(net, P) / (2 * P ** 1.5)


def lvr_book(net: Mapping[float, float], P: float, sigma: float) -> float:
    return lvr_rate(sigma, l_active(net, P), P)


def delta_book(net: Mapping[float, float], P: float) -> float:
    """Δ_book = Σ_{segments above P} L_k (1/√max(p_k, P) − 1/√p_{k+1})."""
    return sum(L * (1 / math.sqrt(max(lo, P)) - 1 / math.sqrt(hi))
               for lo, hi, L in _segments(net) if hi > P)


def strip_bucket_weights(net: Mapping[float, float], edges: Sequence[float]) -> list[float]:
    """ETH per strike bucket: W = ∫ L(K) d(−1/√K) over [K_lo, K_hi] (README §4)."""
    segs = _segments(net)
    out = []
    for k_lo, k_hi in zip(edges[:-1], edges[1:]):
        w = 0.0
        for lo, hi, L in segs:
            a, b = max(lo, k_lo), min(hi, k_hi)
            if b > a:
                w += L * (1 / math.sqrt(a) - 1 / math.sqrt(b))
        out.append(w)
    return out


def strip_bucket_weight_single(L: float, k_lo: float, k_hi: float) -> float:
    """Bucket weight for constant liquidity L over [k_lo, k_hi]."""
    return L * (1 / math.sqrt(k_lo) - 1 / math.sqrt(k_hi))
