"""EIP-712 typed data for ``IPriceOracle.update`` and N-of-M signing.

Proposal ``design/changes/G1-oracle-typed-data.md``: domain ``{name "CuratedPriceOracle", version "1", chainId,
verifyingContract}``; narrow field types that match the oracle's packed storage. The frozen ABI struct stays
full-width (``uint256``/``int256``); EIP-712 encodes every atomic field as one 32-byte word, so a narrow type hashes
the same word as its full-width value whenever the value is in range. The oracle must range-check before hashing.

Live mode signs the digest returned by ``oracle.hashUpdate(u)``; ``digest()`` here is the off-chain twin used in
replay and checked against the chain by the tests.
"""

from __future__ import annotations

from dataclasses import dataclass

from eth_account import Account
from eth_account.messages import encode_typed_data
from eth_utils import keccak

from .reference import LastMove, Observation

DOMAIN_NAME = "CuratedPriceOracle"
DOMAIN_VERSION = "1"

LAST_MOVE_TYPE = "LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)"
PRICE_UPDATE_TYPE = "PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)" + LAST_MOVE_TYPE
LAST_MOVE_TYPEHASH = keccak(text=LAST_MOVE_TYPE)
PRICE_UPDATE_TYPEHASH = keccak(text=PRICE_UPDATE_TYPE)

TYPES = {
    "PriceUpdate": [
        {"name": "price", "type": "uint128"},
        {"name": "sqrtPriceX96", "type": "uint160"},
        {"name": "timestamp", "type": "uint40"},
        {"name": "lastMove", "type": "LastMove"},
    ],
    "LastMove": [
        {"name": "timestamp", "type": "uint40"},
        {"name": "direction", "type": "int8"},
        {"name": "sizeBps", "type": "uint16"},
    ],
}


@dataclass(frozen=True)
class PriceUpdate:
    """Mirror of ``CuratedTypes.PriceUpdate`` with the proposal's range limits enforced on construction."""

    price: int
    sqrt_price_x96: int
    timestamp: int
    last_move: LastMove

    def __post_init__(self):
        lm = self.last_move
        checks = [
            (0 < self.price < 2**128, "price"),
            (0 < self.sqrt_price_x96 < 2**160, "sqrtPriceX96"),
            (0 < self.timestamp < 2**40, "timestamp"),
            (0 <= lm.timestamp < 2**40, "lastMove.timestamp"),
            (lm.direction in (-1, 0, 1), "lastMove.direction"),
            (0 <= lm.size_bps < 2**16, "lastMove.sizeBps"),
            (lm.timestamp <= self.timestamp, "lastMove newer than update"),
            ((lm.timestamp == 0) == (lm.direction == 0), "lastMove timestamp/direction"),
        ]
        bad = [name for ok, name in checks if not ok]
        if bad:
            raise ValueError(f"PriceUpdate out of range: {bad}")

    @classmethod
    def from_observation(cls, o: Observation) -> "PriceUpdate":
        return cls(o.price, o.sqrt_price_x96, o.ts, o.last_move)

    def as_abi_tuple(self) -> tuple:
        """The frozen ABI tuple ``(price, sqrtPriceX96, timestamp, (ts, direction, sizeBps))``."""
        lm = self.last_move
        return (self.price, self.sqrt_price_x96, self.timestamp, (lm.timestamp, lm.direction, lm.size_bps))

    def as_message(self) -> dict:
        lm = self.last_move
        return {
            "price": self.price,
            "sqrtPriceX96": self.sqrt_price_x96,
            "timestamp": self.timestamp,
            "lastMove": {"timestamp": lm.timestamp, "direction": lm.direction, "sizeBps": lm.size_bps},
        }


def domain(chain_id: int, verifying_contract: str) -> dict:
    return {"name": DOMAIN_NAME, "version": DOMAIN_VERSION, "chainId": chain_id, "verifyingContract": verifying_contract}


def digest(u: PriceUpdate, chain_id: int, verifying_contract: str) -> bytes:
    """EIP-712 digest ``keccak(0x1901 ‖ domainSeparator ‖ hashStruct(u))``."""
    m = encode_typed_data(domain_data=domain(chain_id, verifying_contract), message_types=TYPES, message_data=u.as_message())
    return keccak(b"\x19\x01" + m.header + m.body)


class SignerSet:
    """N updater keys. ``sign`` returns 65-byte (r ‖ s ‖ v) signatures sorted by signer address ascending, as
    ``IPriceOracle.update`` requires."""

    def __init__(self, private_keys: list[str]):
        accts = [Account.from_key(k) for k in private_keys]
        if len({a.address.lower() for a in accts}) != len(accts):
            raise ValueError("duplicate signer key")
        self.accounts = sorted(accts, key=lambda a: int(a.address, 16))

    @property
    def addresses(self) -> list[str]:
        return [a.address for a in self.accounts]

    def sign(self, digest_: bytes, quorum: int | None = None) -> list[bytes]:
        if len(digest_) != 32:
            raise ValueError("digest must be 32 bytes")
        use = self.accounts[: quorum or len(self.accounts)]
        return [bytes(a.unsafe_sign_hash(digest_).signature) for a in use]
