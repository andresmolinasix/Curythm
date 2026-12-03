"""GapTrigger reference (B2): research Step 4 signed deviation minus fee, x = d − fee, surcharge iff x > δ.

Definition (research/curated/c2_swaps.py, c8_step4.py):
    gap = (P_pool_pre − P_ref) / P_ref
    d   = −sign(q) · gap            q = ETH received by the trader (q > 0: ETH buy, zeroForOne == false)
    x   = d − fee_rate              surcharge iff x > δ
Units here: prices in USDC per ETH scaled 1e18 (P_ref = oracle.price), fee and δ in pips (1e6 = 100 %).

Two variants:
    flag_exact  exact rational arithmetic on the exact pool price s² · 1e30 / 2^192 (no rounding at all)
    flag_int    the integer path src/GapTrigger.sol takes (pool price floored twice, then an exact comparison)

Standard library only: forge runs this with `python -I` (no site-packages).

ffi (diff/GapTriggerDiff.t.sol):
    python -I test/reference/gap.py flag <zeroForOne 0|1> <sqrtPriceX96> <priceWad> <feePips> <deltaPips>
prints 0x + abi.encode(uint256 flagInt, uint256 flagExact, uint256 poolPriceWad).
"""
import sys
from fractions import Fraction

Q96 = 1 << 96
PIPS = 10**6
MAX_PRICE = (1 << 128) - 1


def pool_price_int(sqrt_price_x96: int) -> int:
    """⌊⌊s² / 2^96⌋ · 1e30 / 2^96⌋, as GapTrigger.poolPrice."""
    return (sqrt_price_x96 * sqrt_price_x96 // Q96) * 10**30 // Q96


def pool_price_exact(sqrt_price_x96: int) -> Fraction:
    return Fraction(sqrt_price_x96 * sqrt_price_x96 * 10**30, Q96 * Q96)


def _valid(sqrt_price_x96: int, price: int) -> bool:
    return sqrt_price_x96 != 0 and 0 < price <= MAX_PRICE


def d_exact(zero_for_one: bool, sqrt_price_x96: int, price: int) -> Fraction:
    """Signed deviation d as an exact fraction (1 = 100 %)."""
    pool = pool_price_exact(sqrt_price_x96)
    gap = (pool - price) / price
    return gap if zero_for_one else -gap  # −sign(q): q < 0 for sells (zeroForOne), q > 0 for buys


def flag_exact(zero_for_one: bool, sqrt_price_x96: int, price: int, fee_pips: int, delta_pips: int) -> bool:
    if not _valid(sqrt_price_x96, price):
        return False
    return d_exact(zero_for_one, sqrt_price_x96, price) - Fraction(fee_pips, PIPS) > Fraction(delta_pips, PIPS)


def flag_int(zero_for_one: bool, sqrt_price_x96: int, price: int, fee_pips: int, delta_pips: int) -> bool:
    if not _valid(sqrt_price_x96, price):
        return False
    pool = pool_price_int(sqrt_price_x96)
    diff = pool - price if zero_for_one else price - pool
    return diff * PIPS > (fee_pips + delta_pips) * price


def _word(v: int) -> str:
    return format(v % (1 << 256), "064x")


def main(argv):
    if len(argv) != 7 or argv[1] != "flag":
        sys.exit("usage: gap.py flag <zeroForOne 0|1> <sqrtPriceX96> <priceWad> <feePips> <deltaPips>")
    zfo = argv[2] == "1"
    s, p, fee, delta = int(argv[3]), int(argv[4]), int(argv[5]), int(argv[6])
    fi = flag_int(zfo, s, p, fee, delta)
    fe = flag_exact(zfo, s, p, fee, delta)
    sys.stdout.write("0x" + _word(int(fi)) + _word(int(fe)) + _word(pool_price_int(s)))


if __name__ == "__main__":
    main(sys.argv)
