"""Local Anvil node and deployment of the test-only oracle model (``test/keepers/OracleTypedDataModel.sol``).

Used by the G1 tests and the cost tool. Run ``forge build`` first (artifacts in ``out/``).
"""

from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
import time
from contextlib import contextmanager

from eth_account import Account
from web3 import Web3

from .submitter import REPO

# Anvil's default dev account 0 (public test key, never use on a real chain).
DEV_KEY = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def available() -> bool:
    return shutil.which("anvil") is not None and os.path.exists(model_artifact_path())


def model_artifact_path() -> str:
    return os.path.join(REPO, "out", "OracleTypedDataModel.sol", "OracleTypedDataModel.json")


@contextmanager
def anvil(timestamp: int, hardfork: str = "osaka"):
    """Start Anvil with genesis at ``timestamp`` (replay data lies in the past); yields a connected Web3."""
    port = _free_port()
    proc = subprocess.Popen(
        ["anvil", "--port", str(port), "--hardfork", hardfork, "--timestamp", str(timestamp), "--silent"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        w3 = Web3(Web3.HTTPProvider(f"http://127.0.0.1:{port}", request_kwargs={"timeout": 30}))
        for _ in range(100):
            try:
                if w3.is_connected():
                    break
            except Exception:
                pass
            time.sleep(0.1)
        else:
            raise RuntimeError("anvil did not start")
        yield w3
    finally:
        proc.terminate()
        proc.wait(10)


def deploy_model(w3: Web3, signers: list[str], quorum: int, max_change_bps: int = 10_000, max_future_drift: int = 1):
    with open(model_artifact_path(), encoding="utf-8") as f:
        art = json.load(f)
    c = w3.eth.contract(abi=art["abi"], bytecode=art["bytecode"]["object"])
    acct = Account.from_key(DEV_KEY)
    tx = c.constructor(signers, quorum, max_change_bps, max_future_drift).build_transaction(
        {"from": acct.address, "nonce": w3.eth.get_transaction_count(acct.address)}
    )
    h = w3.eth.send_raw_transaction(acct.sign_transaction(tx).raw_transaction)
    rc = w3.eth.wait_for_transaction_receipt(h)
    return w3.eth.contract(address=rc["contractAddress"], abi=art["abi"])
