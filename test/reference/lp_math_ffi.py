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
"""
import importlib.util
import os
import sys
from decimal import Decimal, getcontext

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
    else:
        raise SystemExit(f"unknown mode {mode}")
    sys.stdout.write(encode(out))


if __name__ == "__main__":
    main(sys.argv[1:])
