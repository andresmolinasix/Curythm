"""Submit signed updates to an ``IPriceOracle`` over JSON-RPC (Anvil in G1; any chain in I2).

The submitter asks the oracle for the digest (``hashUpdate``), so signatures always match the deployed contract's
EIP-712 encoding; with ``check_digest`` it also requires the local digest (``typed_data.digest``) to be equal, which
pins the proposal in ``design/changes/G1-oracle-typed-data.md``. Updates are relayed permissionlessly by ``sender``.
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass

from eth_account import Account
from web3 import Web3

from .typed_data import PriceUpdate, SignerSet, digest

WARP_GAS_LIMIT = 1_000_000
REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def load_abi(contract: str = "IPriceOracle", source: str | None = None) -> list:
    """ABI from the Foundry artifact (``forge build`` first)."""
    path = os.path.join(REPO, "out", source or f"{contract}.sol", f"{contract}.json")
    with open(path, encoding="utf-8") as f:
        return json.load(f)["abi"]


class DigestMismatch(RuntimeError):
    pass


@dataclass
class SubmitResult:
    tx_hash: str
    gas_used: int
    status: int
    calldata_bytes: int
    raw_tx: bytes


class OracleSubmitter:
    def __init__(
        self,
        w3: Web3,
        oracle: str,
        signers: SignerSet,
        sender_key: str,
        quorum: int | None = None,
        priority_fee_wei: int | None = None,
        check_digest: bool = True,
        warp: bool = False,
    ):
        """``warp``: replay on Anvil, set the next block's timestamp to the update's timestamp before sending."""
        self.w3 = w3
        self.oracle = w3.eth.contract(address=Web3.to_checksum_address(oracle), abi=load_abi())
        self.signers, self.quorum = signers, quorum
        self.sender = Account.from_key(sender_key)
        self.priority_fee_wei = priority_fee_wei
        self.check_digest, self.warp = check_digest, warp
        self.chain_id = w3.eth.chain_id
        self._nonce = w3.eth.get_transaction_count(self.sender.address)

    def onchain_digest(self, u: PriceUpdate) -> bytes:
        return bytes(self.oracle.functions.hashUpdate(u.as_abi_tuple()).call())

    def submit(self, u: PriceUpdate) -> SubmitResult:
        d = self.onchain_digest(u)
        if self.check_digest and d != digest(u, self.chain_id, self.oracle.address):
            raise DigestMismatch(f"on-chain digest {d.hex()} != local for ts {u.timestamp}")
        sigs = self.signers.sign(d, self.quorum)
        if self.warp:
            self.w3.provider.make_request("evm_setNextBlockTimestamp", [u.timestamp])
        params = {"from": self.sender.address, "nonce": self._nonce, "chainId": self.chain_id}
        if self.warp:
            # eth_estimateGas runs on the latest block, not the warped next one, and would hit TimestampInFuture.
            params["gas"] = WARP_GAS_LIMIT
        if self.priority_fee_wei is not None:
            base = self.w3.eth.get_block("latest")["baseFeePerGas"]
            params |= {"maxPriorityFeePerGas": self.priority_fee_wei, "maxFeePerGas": 2 * base + self.priority_fee_wei}
        tx = self.oracle.functions.update(u.as_abi_tuple(), sigs).build_transaction(params)
        signed = self.sender.sign_transaction(tx)
        h = self.w3.eth.send_raw_transaction(signed.raw_transaction)
        self._nonce += 1
        rc = self.w3.eth.wait_for_transaction_receipt(h)
        return SubmitResult(h.hex(), rc["gasUsed"], rc["status"], (len(tx["data"]) - 2) // 2, bytes(signed.raw_transaction))
