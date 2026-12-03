"""ffi bridge from Forge to lp_math.py for the C1 differential fuzz (test/differential/, profile `diff`).

Usage: python -I test/reference/lp_math_ffi.py <mode> <int args...>
All inputs and outputs are values x 1e18 (WAD) as decimal integers, except the raw mode (see below).
Output: 0x-prefixed ABI encoding of int256 words (static tuple), which vm.ffi returns as bytes.

Modes:
  single L P Pa Pb sigma           -> x, y, value, delta, gamma, cashGamma, xMax, lvrPerYear
  market V0 P Pa Pb feesPerYear    -> L, sigmaFee(feesPerYear, L, P)
  book P L1 Pa1 Pb1 L2 Pa2 Pb2 L3 Pa3 Pb3 E0 E1 E2 E3
                                   -> lActive, deltaBook, gammaBook, bucket0, bucket1, bucket2
  strip L kLo kHi                  -> stripBucketWeightSingle
  raw sqrtPriceX96 tickLower tickUpper liquidityRaw (plain integers)
                                   -> amount0 (wei, 1e18), amount1 (USDC x 1e18), gamma, cashGamma
  liquidity_exact V0 P Pa Pb       -> floor(L x 1e18) computed exactly (Decimal, 80 significant digits), not
                                      through lp_math.py floats: checks LPMath's rounding direction.
  single_exact L P Pa Pb           -> floor of x, y, value, xMax; ceil of delta, |gamma|, |cashGamma| (Decimal, 80
                                      digits), all x 1e18: amounts must be <= them, Greeks >= them.
  lvr_exact sigma L P               -> ceil(sigma^2 L sqrt(P) / 4 x 1e18) (Decimal, 80 digits): lvrRate must be >= it.
  raw_greeks_exact s sb liquidityRaw (in range)
                                   -> ceil of delta (amount0 from s to sb), |gamma|, |cashGamma| x 1e18, exact
                                      rationals (Fraction): Greeks must be >= them.
"""
import importlib.util
import os
import sys
from decimal import ROUND_CEILING, ROUND_FLOOR, Decimal, getcontext, localcontext
from fractions import Fraction
from math import ceil

getcontext().prec = 60
_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("lp_math", os.path.join(_here, "lp_math.py"))
m = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(m)


def f(s: str) -> float:
    """WAD decimal string -> float."""
    return float(Decimal(s) / Decimal(10) ** 18)


def wad(v: float) -> int:
    return int((Decimal(repr(v)) * Decimal(10) ** 18).to_integral_value())


def encode(values) -> str:
    return "0x" + "".join((wad(v) % 2**256).to_bytes(32, "big").hex() for v in values)


def encode_ints(values) -> str:
    return "0x" + "".join((v % 2**256).to_bytes(32, "big").hex() for v in values)


def liquidity_exact(V0: int, P: int, Pa: int, Pb: int) -> int:
    """floor(L x 1e18) for L = V0 / (2 sqrt(P) - sqrt(Pa) - P / sqrt(Pb)), inputs x 1e18."""
    with localcontext() as ctx:
        ctx.prec = 80
        d = lambda x: Decimal(x) / Decimal(10) ** 18
        den = 2 * d(P).sqrt() - d(Pa).sqrt() - d(P) / d(Pb).sqrt()
        return int((d(V0) / den * Decimal(10) ** 18).to_integral_value(rounding=ROUND_FLOOR))


def single_exact(L: int, P: int, Pa: int, Pb: int) -> list:
    with localcontext() as ctx:
        ctx.prec = 80
        W = Decimal(10) ** 18
        l, p, a, b = (Decimal(v) / W for v in (L, P, Pa, Pb))
        if p <= a:
            x, y = l * (1 / a.sqrt() - 1 / b.sqrt()), Decimal(0)
        elif p >= b:
            x, y = Decimal(0), l * (b.sqrt() - a.sqrt())
        else:
            x, y = l * (1 / p.sqrt() - 1 / b.sqrt()), l * (p.sqrt() - a.sqrt())
        in_range = a < p < b
        g = l / (2 * p * p.sqrt()) if in_range else Decimal(0)
        cg = l * p.sqrt() / 2 if in_range else Decimal(0)
        fl = lambda v: int((v * W).to_integral_value(rounding=ROUND_FLOOR))
        ce = lambda v: int((v * W).to_integral_value(rounding=ROUND_CEILING))
        return [fl(x), fl(y), fl(x * p + y), fl(l * (1 / a.sqrt() - 1 / b.sqrt())), ce(x), ce(g), ce(cg)]


def lvr_exact(sigma: int, L: int, P: int) -> int:
    with localcontext() as ctx:
        ctx.prec = 80
        W = Decimal(10) ** 18
        s, l, p = (Decimal(v) / W for v in (sigma, L, P))
        return int((s * s * l * p.sqrt() / 4 * W).to_integral_value(rounding=ROUND_CEILING))


def raw_greeks_exact(s: int, sb: int, lraw: int) -> list:
    q96 = 2**96
    amount0 = Fraction(lraw * q96 * (sb - s), s * sb)
    gamma = Fraction(lraw * 2**288, 2 * 10**12 * s**3)
    cash = Fraction(lraw * s * 10**12, 2 * q96)
    return [ceil(amount0), ceil(gamma), ceil(cash)]


def main(argv):
    mode, a = argv[0], argv[1:]
    if mode == "single":
        L, P, Pa, Pb, sigma = map(f, a)
        x, y = m.amounts(L, P, Pa, Pb)
        out = [x, y, m.value(L, P, Pa, Pb), m.delta(L, P, Pa, Pb), m.gamma(L, P, Pa, Pb),
               m.cash_gamma(L, P, Pa, Pb), m.x_max(L, Pa, Pb), m.lvr_rate(sigma, L, P)]
    elif mode == "market":
        V0, P, Pa, Pb, fees = map(f, a)
        L = m.liquidity_from_value(V0, P, Pa, Pb)
        out = [L, m.sigma_fee(fees, L, P)]
    elif mode == "book":
        v = list(map(f, a))
        P, ps, edges = v[0], [tuple(v[1 + 3 * i: 4 + 3 * i]) for i in range(3)], v[10:14]
        net = m.liquidity_net_from_positions(ps)
        out = [m.l_active(net, P), m.delta_book(net, P), m.gamma_book(net, P), *m.strip_bucket_weights(net, edges)]
    elif mode == "strip":
        L, lo, hi = map(f, a)
        out = [m.strip_bucket_weight_single(L, lo, hi)]
    elif mode == "raw":
        s, tl, tu, lraw = (int(x) for x in a)
        P, Pa, Pb = m.sqrtpx96_to_price(s), m.tick_to_price(tl), m.tick_to_price(tu)
        L = m.liquidity_raw_to_human(lraw)
        x, y = m.amounts(L, P, Pa, Pb)
        out = [x, y, m.gamma(L, P, Pa, Pb), m.cash_gamma(L, P, Pa, Pb)]
    elif mode == "single_exact":
        sys.stdout.write(encode_ints(single_exact(*(int(x) for x in a))))
        return
    elif mode == "lvr_exact":
        sys.stdout.write(encode_ints([lvr_exact(*(int(x) for x in a))]))
        return
    elif mode == "raw_greeks_exact":
        sys.stdout.write(encode_ints(raw_greeks_exact(*(int(x) for x in a))))
        return
    elif mode == "liquidity_exact":
        sys.stdout.write(encode_ints([liquidity_exact(*(int(x) for x in a))]))
        return
    else:
        raise SystemExit(f"unknown mode {mode}")
    sys.stdout.write(encode(out))


if __name__ == "__main__":
    main(sys.argv[1:])
