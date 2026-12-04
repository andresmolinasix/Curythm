"""DEMO ONLY: volatility scenario runner for the deployed Curated Liquidity stack.

Drives one market story through the real contracts and narrates what each part of the engine does:

  0. setup     deposit + deployIdle if the strategy holds no position yet
  1. calm      small moves (< 5 bps): ordinary swaps pay the base fee (0.30%)
  2. shock     +1.5% in three signed pushes; arbitrage chasing each move is flagged and pays 0.60% (12 s window);
               a swap against the move pays 0.30%; the hedge keeper answers HedgeIntentRaised
  3. trend     the market walks out of the range; the hook emits OutOfRange; the keeper re-centres
  4. stall     price pushes stop: past 330 s the hook alerts, past 360 s the price is stale (base fee, NAV
               blocks deposits)
  5. recovery  a fresh signed price; deposits work again; a small redeem

Every price is signed by 2 of the 3 oracle signers (EIP-712, the contract's own digest) and sent as an ordinary
transaction; swaps go through the v4 PoolSwapTest router into the hooked pool.

Clock: on Anvil the runner skips time forward (evm_increaseTime), so the whole story takes about a minute; on a
live network (Unichain Sepolia) it waits in real time (~15 min, mostly the 6-minute stall).

Usage:  python script/demo/scenario.py --env <file> [--phases calm,shock,trend,stall,recovery] [--pace 1.0]
The env file holds KEY=VALUE lines (`;` also separates): R (RPC URL), V, S, O, U, H, RT (vault, strategy, oracle,
USDC, hook, swap router), KK (keeper/trader key, a throwaway demo key), ORACLE_SIGNER_KEY_A/B/C, and optionally
REPORTER (MockHedgeReporter) and ENGINE (RiskEngine). Keys are read, never printed.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
import time
from pathlib import Path

from eth_account import Account
from web3 import Web3

ROOT = Path(__file__).resolve().parents[2]
Q96 = 2**96
DYNAMIC_FEE_FLAG = 0x800000
TICK_SPACING = 60
MIN_SQRT = 4295128739 + 1
MAX_SQRT = 1461446703485210103287273052203988822378723970342 - 1
ERRORS = {"0x6b1691cd": "StrategyManager__OracleStale (price too old: NAV, deposits and withdrawals paused)"}
ALERTS = {1: "oracle age > alert (330 s)", 2: "oracle stale (> 360 s)", 6: "pool vs oracle deviation"}


def abi(name: str, file: str | None = None) -> list:
    return json.loads((ROOT / "out" / f"{file or name}.sol" / f"{name}.json").read_text(encoding="utf-8"))["abi"]


def load_env(path: str) -> dict[str, str]:
    env: dict[str, str] = {}
    for part in re.split(r"[;\n]", Path(path).read_text(encoding="utf-8")):
        part = part.strip()
        if part.startswith("export "):
            part = part[7:]
        for tok in part.split():
            if "=" in tok:
                k, v = tok.split("=", 1)
                env[k] = v
    return env


def sqrt_from_price(price_wad: int) -> int:
    # price_wad = s^2 / 2^192 * 1e30  ->  s = sqrt(price_wad * 2^192 / 1e30)
    return math.isqrt(price_wad * 2**192 // 10**30)


def price_from_sqrt(s: int) -> int:
    return (s * s // Q96) * 10**30 // Q96


def usd(x: int) -> str:
    return f"{x / 1e6:,.2f}"


class Demo:
    def __init__(self, env: dict[str, str], pace: float):
        self.w3 = Web3(Web3.HTTPProvider(env["R"], request_kwargs={"timeout": 60}))
        self.pace = pace
        self.anvil = "anvil" in self.w3.client_version.lower()
        self.me = Account.from_key(env["KK"])
        signers = [Account.from_key(env[f"ORACLE_SIGNER_KEY_{c}"]) for c in "ABC"]
        self.signers = sorted(signers, key=lambda a: int(a.address, 16))[:2]
        c = self.w3.eth.contract
        a = Web3.to_checksum_address
        self.vault = c(a(env["V"]), abi=abi("CuratedVault"))
        self.sm = c(a(env["S"]), abi=abi("StrategyManager"))
        self.oracle = c(a(env["O"]), abi=abi("PriceOracle"))
        self.usdc = c(a(env["U"]), abi=abi("MockERC20"))
        self.hook = c(a(env["H"]), abi=abi("CuratedHook"))
        self.router = c(a(env["RT"]), abi=abi("PoolSwapTest"))
        self.engine = c(a(env.get("ENGINE") or self.hook.functions.riskEngine().call()), abi=abi("RiskEngine"))
        rep = env.get("REPORTER") or self.engine.functions.hedgeReporter().call()
        self.reporter = c(a(rep), abi=abi("MockHedgeReporter"))
        self.key = (
            "0x0000000000000000000000000000000000000000",
            self.usdc.address,
            DYNAMIC_FEE_FLAG,
            TICK_SPACING,
            self.hook.address,
        )
        self.hedge_nonce = self.reporter.functions.latest().call()[7]
        self.nonce = self.w3.eth.get_transaction_count(self.me.address)

    # ------------------------------------------------------------------ plumbing
    def wait(self, seconds: int, why: str = "") -> None:
        if why:
            print(f"   ... {seconds} s {why}")
        if self.anvil:
            self.w3.provider.make_request("evm_increaseTime", [seconds])
            self.w3.provider.make_request("evm_mine", [])
        else:
            time.sleep(seconds)
        time.sleep(0.4 * self.pace)  # readable pacing for the audience

    def now(self) -> int:
        return self.w3.eth.get_block("latest")["timestamp"]

    def send(self, fn, value: int = 0, label: str = ""):
        try:
            tx = fn.build_transaction(
                {"from": self.me.address, "nonce": self.nonce, "value": value, "chainId": self.w3.eth.chain_id}
            )
            tx["gas"] = int(tx["gas"] * 1.3)
        except Exception as e:  # revert: show why, don't send
            msg = str(e)
            for sel, name in ERRORS.items():
                if sel in msg:
                    msg = name
            print(f"   x {label or fn.fn_name} reverts: {msg[:160]}")
            return None
        signed = self.me.sign_transaction(tx)
        h = self.w3.eth.send_raw_transaction(signed.raw_transaction)
        self.nonce += 1
        r = self.w3.eth.wait_for_transaction_receipt(h, timeout=180)
        if r.status != 1:
            print(f"   x {label or fn.fn_name} failed in tx {h.hex()}")
        return r

    def events(self, receipt):
        out = []
        for ev in ("SwapClassified", "OutOfRange", "Alert", "HedgeIntentRaised"):
            for log in getattr(self.hook.events, ev)().process_receipt(receipt, errors=__import__("web3").logs.DISCARD):
                out.append((ev, log["args"]))
        return out

    # ------------------------------------------------------------------ actions
    def oracle_price(self) -> int:
        return self.oracle.functions.read().call()[0]

    def pool_sqrt(self) -> int:
        sv = self.w3.eth.contract(
            Web3.to_checksum_address("0xc199F1072a74D4e905ABa1A84d9a45E2546B6222"),
            abi=[{"name": "getSlot0", "type": "function", "stateMutability": "view",
                  "inputs": [{"name": "id", "type": "bytes32"}],
                  "outputs": [{"name": "s", "type": "uint160"}, {"name": "t", "type": "int24"},
                              {"name": "p", "type": "uint24"}, {"name": "l", "type": "uint24"}]}],
        )
        pid = Web3.keccak(
            self.w3.codec.encode(["address", "address", "uint24", "int24", "address"], list(self.key))
        )
        self.pool_id = pid
        return sv.functions.getSlot0(pid).call()[0]

    def push(self, price_wad: int, move: tuple[int, int] | None) -> None:
        """Signed 2-of-3 update at price_wad. move=(direction, sizeBps) records a new lastMove now."""
        s = sqrt_from_price(price_wad)
        p = price_from_sqrt(s)
        ts = self.now()
        st = self.oracle.functions.read().call()
        prev_move = st[3]
        lm = (ts, move[0], move[1]) if move else tuple(prev_move)
        u = (p, s, ts, lm)
        digest = self.oracle.functions.hashUpdate(u).call()
        sigs = []
        for acct in self.signers:
            sig = Account.unsafe_sign_hash(digest, acct.key)
            sigs.append(sig.r.to_bytes(32, "big") + sig.s.to_bytes(32, "big") + bytes([sig.v]))
        r = self.send(self.oracle.functions.update(u, sigs), label="oracle.update")
        if r is not None and r.status == 1:
            tag = f"  lastMove {'+' if move[0] > 0 else '-'}{move[1]} bps" if move else ""
            print(f"   oracle  {p / 1e18:,.2f} USDC/ETH  (2-of-3 signed){tag}")

    def swap_to(self, price_wad: int, label: str) -> None:
        """Arbitrage: trade the pool to price_wad (exact input, stops at the price limit)."""
        target = sqrt_from_price(price_wad)
        cur = self.pool_sqrt()
        if target == cur:
            return
        zero_for_one = target < cur  # price down -> sell ETH
        if zero_for_one:
            amount, value = -int(0.05e18), int(0.05e18)
        else:
            amount, value = -int(100_000e6), 0
        self._swap(zero_for_one, amount, target, value, label)

    def swap_size(self, zero_for_one: bool, size: int, label: str) -> None:
        limit = MIN_SQRT if zero_for_one else MAX_SQRT
        self._swap(zero_for_one, -size, limit, size if zero_for_one else 0, label)

    def _swap(self, zero_for_one, amount, limit, value, label):
        r = self.send(
            self.router.functions.swap(self.key, (zero_for_one, amount, limit), (False, False), b""),
            value=value,
            label=label,
        )
        if r is None or r.status != 1:
            return
        for ev, a in self.events(r):
            if ev == "SwapClassified":
                side = "sell ETH" if a["zeroForOne"] else "buy ETH "
                vol = abs(a["amount1"]) / 1e6
                tag = "FLAGGED toxic" if a["flagged"] else "ordinary"
                print(f"   swap    {label:<22} {side} {vol:>9,.2f} USDC  fee {a['feePips'] / 1e4:.2f}%  {tag}"
                      f"  (oracle age {a['oracleAge']} s)")
            elif ev == "OutOfRange":
                print(f"   hook    OutOfRange: tick {a['tick']} outside [{a['tickLower']}, {a['tickUpper']}]")
            elif ev == "Alert" and a["code"] != 6:  # pool-vs-oracle drift alerts are routine on a 1k pool
                print(f"   hook    ALERT {ALERTS.get(a['code'], a['code'])}: {a['value']}")
            elif ev == "HedgeIntentRaised":
                i = a["intent"]
                pending = getattr(self, "last_intent", None) is not None
                self.last_intent = i
                if pending:
                    continue  # already announced; the hedge keeper answers once per phase step
                print(f"   risk    HedgeIntentRaised: book delta {i['deltaBook'] / 1e18:+.4f} ETH, hedge "
                      f"{i['hedgePosition'] / 1e18:+.4f}, gap {i['gap'] / 1e18:+.4f} > band {i['band'] / 1e18:.4f}")

    def hedge(self) -> None:
        i = getattr(self, "last_intent", None)
        if i is None:
            return
        target = -int(i['deltaBook'])  # short the whole book delta
        self.hedge_nonce += 1
        rep = (target, 0, 0, 0, 0, 0, self.now(), self.hedge_nonce)
        r = self.send(self.reporter.functions.report(rep, b""), label="hedge report")
        if r is not None and r.status == 1:
            print(f"   hedge   keeper shorts {-target / 1e18:.4f} ETH on the perp venue (simulated), reports on-chain")
        self.last_intent = None

    def status(self, title: str) -> None:
        rs = self.engine.functions.riskState().call()
        try:
            nav = usd(self.sm.functions.totalNav().call())
        except Exception:
            nav = "blocked (StrategyManager__OracleStale)"
        pos = self.sm.functions.activePosition().call()
        print(f"   state   [{title}] NAV {nav} USDC | swaps {rs[0]} (flagged {rs[1]}) | fees: flagged "
              f"{usd(rs[4])} / ordinary {usd(rs[5])} USDC | range [{pos[0]}, {pos[1]}] | hedge {rs[10] / 1e18:+.4f} ETH")

    # ------------------------------------------------------------------ phases
    def approvals(self) -> None:
        """USDC approvals for the vault and the swap router; runs before any phase (a fresh deploy has none)."""
        for spender in (self.vault.address, self.router.address):
            if self.usdc.functions.allowance(self.me.address, spender).call() < 2**128:
                self.send(self.usdc.functions.approve(spender, 2**256 - 1), label="approve")

    def setup(self) -> None:
        print("\n== 0. Setup: deposit and deploy into the pool ==")
        pos = self.sm.functions.activePosition().call()
        if pos[2] > 0:
            print("   strategy already has a position")
        else:
            self.send(self.vault.functions.deposit(1_000_000_000, self.me.address), label="deposit")
            print("   vault   deposit 1,000.00 USDC")
            self.send(self.sm.functions.deployIdle((0, b"", self.now() + 600)), label="deployIdle")
            print("   keeper  deployIdle: liquidity in range, 15% buffer kept")
        self.status("setup")

    def calm(self) -> None:
        print("\n== 1. Calm market: small moves, ordinary flow, base fee ==")
        p = self.oracle_price()
        for i, bps in enumerate([2, -3, 1]):
            self.wait(15, "")
            p = p * (10_000 + bps) // 10_000
            self.push(p, None)
            self.swap_to(p, "arbitrage (calm)")
            self.swap_size(i % 2 == 0, int(0.003e18) if i % 2 == 0 else 15_000_000, "retail")
        self.status("calm")

    def shock(self) -> None:
        print("\n== 2. Shock: ETH +1.5% in three steps; chasing flow pays the surcharge ==")
        p = self.oracle_price()
        for step in range(3):
            self.wait(20, "")
            p = p * 10_050 // 10_000
            self.push(p, (1, 50))
            self.wait(1)
            self.swap_to(p, "arbitrage chases +50")
            self.swap_size(True, int(0.004e18), "retail against move")
            self.hedge()
        self.wait(15, "the 12 s surcharge window closes")
        self.swap_size(False, 20_000_000, "retail after window")
        self.hedge()
        self.status("shock")

    def trend(self) -> None:
        print("\n== 3. Trend: ETH keeps rising and leaves the liquidity range; the keeper re-centres ==")
        p = self.oracle_price()
        pos = self.sm.functions.activePosition().call()
        hi_price = price_from_sqrt(int(1.0001 ** (pos[1] / 2) * Q96))
        while p < hi_price * 10_060 // 10_000:
            self.wait(30, "")
            p = min(p * 10_120 // 10_000, hi_price * 10_080 // 10_000)
            self.push(p, (1, 120))
            self.wait(1)
            self.swap_to(p, "arbitrage chases +120")
        needed, reason = self.sm.functions.shouldRecentre().call()
        print(f"   keeper  shouldRecentre: {needed} (reason {reason})")
        if needed:
            r = self.send(self.sm.functions.recentre((0, b"", self.now() + 600)), label="recentre")
            if r is not None and r.status == 1:
                pos = self.sm.functions.activePosition().call()
                print(f"   keeper  re-centred: new range [{pos[0]}, {pos[1]}]; imbalance swapped on the external venue")
                for ev, a in self.events(r):
                    if ev == "HedgeIntentRaised":
                        self.last_intent = a["intent"]
        self.hedge()
        self.status("trend")

    def stall(self) -> None:
        print("\n== 4. Oracle stall: the signers stop; the hook and the vault protect themselves ==")
        last = self.oracle.functions.read().call()[2]
        self.wait(max(1, last + 335 - self.now()), "with no price update (alert age 330 s)")
        self.swap_size(True, int(0.002e18), "retail, price 335 s old")
        self.wait(30, "more (max age 360 s)")
        self.swap_size(True, int(0.002e18), "retail, price stale")
        print("   vault   try a 100 USDC deposit:")
        self.send(self.vault.functions.deposit(100_000_000, self.me.address), label="deposit")
        self.status("stall")

    def recovery(self) -> None:
        print("\n== 5. Recovery: a fresh signed price; deposits reopen ==")
        p = price_from_sqrt(self.pool_sqrt())
        self.push(p, None)
        self.send(self.vault.functions.deposit(100_000_000, self.me.address), label="deposit")
        print("   vault   deposit 100.00 USDC accepted")
        shares = self.vault.functions.balanceOf(self.me.address).call() // 20
        before = self.usdc.functions.balanceOf(self.me.address).call()
        self.send(self.vault.functions.redeem(shares, self.me.address, self.me.address), label="redeem")
        got = self.usdc.functions.balanceOf(self.me.address).call() - before
        print(f"   vault   redeemed 5% of shares for {usd(got)} USDC")
        self.status("end")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--env", required=True)
    ap.add_argument("--phases", default="setup,calm,shock,trend,stall,recovery")
    ap.add_argument("--pace", type=float, default=1.0, help="extra pause per step for the audience (x 0.4 s)")
    a = ap.parse_args()
    d = Demo(load_env(a.env), a.pace)
    print(f"Curated Liquidity: volatility scenario on chain {d.w3.eth.chain_id} "
          f"({'Anvil, time skipped' if d.anvil else 'live network, real time'})")
    d.approvals()
    for ph in a.phases.split(","):
        getattr(d, ph.strip())()
    print("\nScenario complete.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
