"""Anvil: local digest == on-chain ``hashUpdate``; the submitter replays the CI hour into the oracle model.

Skipped when ``anvil`` or the Forge artifacts (``forge build``) are missing. The model is the test-only
``test/keepers/OracleTypedDataModel.sol`` (proposal ``design/changes/G1-oracle-typed-data.md``), not Lane A's oracle.
"""

import os

import pytest
from web3.exceptions import ContractLogicError

from keepers.oracle_updater import anvil as A
from keepers.oracle_updater.policy import PushPolicy
from keepers.oracle_updater.reference import ReferenceState
from keepers.oracle_updater.replay import run
from keepers.oracle_updater.source import FixtureSource
from keepers.oracle_updater.submitter import DigestMismatch, OracleSubmitter
from keepers.oracle_updater.typed_data import PriceUpdate, SignerSet, digest

pytestmark = pytest.mark.skipif(not A.available(), reason="needs anvil and forge build artifacts")

BARS = os.path.join(os.path.dirname(__file__), "..", "..", "test", "fixtures", "g1", "ci_hour_bars.csv.gz")
START = 1795240801
KEYS = ["0x" + f"{i:064x}" for i in (101, 202, 303)]


@pytest.fixture(scope="module")
def chain():
    with A.anvil(timestamp=START - 3600) as w3:
        yield w3


def _updates(n):
    st, out = ReferenceState(), []
    for b in FixtureSource(BARS):
        o = st.update(b.ts, b.eth_close, b.usdc_close)
        if o.ts >= START and (o.is_move or not out):
            out.append(PriceUpdate.from_observation(o))
            if len(out) == n:
                return out
    return out


def test_local_digest_equals_onchain(chain):
    signers = SignerSet(KEYS)
    oracle = A.deploy_model(chain, signers.addresses, 2)
    for u in _updates(50):
        onchain = bytes(oracle.functions.hashUpdate(u.as_abi_tuple()).call())
        assert onchain == digest(u, chain.eth.chain_id, oracle.address)


def test_submitter_replays_ci_hour(chain):
    signers = SignerSet(KEYS)
    oracle = A.deploy_model(chain, signers.addresses, 2)
    sub = OracleSubmitter(chain, oracle.address, signers, A.DEV_KEY, quorum=2, warp=True)
    p = PushPolicy(heartbeat_s=300)
    st = run(FixtureSource(BARS), p, submitter=sub, start_ts=START)
    assert st.pushes == len(st.gas) and st.pushes > 354
    state = oracle.functions.read().call()
    last = None
    ref = ReferenceState()
    for b in FixtureSource(BARS):
        last = ref.update(b.ts, b.eth_close, b.usdc_close)
    # the last push is the last signal or heartbeat; read() returns exactly what was signed
    assert state[2] <= last.ts and state[0] > 0
    assert all(40_000 < g < 120_000 for g in st.gas)


def test_submitter_rejects_foreign_digest(chain):
    """A deployed oracle with a different encoding (here: other domain) is caught before signing."""
    signers = SignerSet(KEYS)
    oracle = A.deploy_model(chain, signers.addresses, 1)
    sub = OracleSubmitter(chain, oracle.address, signers, A.DEV_KEY, quorum=1)
    sub.chain_id = 1  # simulate a local/remote domain mismatch
    with pytest.raises(DigestMismatch):
        sub.submit(_updates(1)[0])


def test_oracle_rejects_unknown_signer(chain):
    oracle = A.deploy_model(chain, SignerSet(KEYS).addresses, 1)
    stranger = SignerSet(["0x" + "77" * 32])
    sub = OracleSubmitter(chain, oracle.address, stranger, A.DEV_KEY, quorum=1, warp=True)
    u = _updates(1)[0]
    r = sub.submit(PriceUpdate(u.price, u.sqrt_price_x96, u.timestamp + 10_000, u.last_move))
    assert r.status == 0  # warp mode sends with a fixed gas limit, so the revert is mined
    sub_est = OracleSubmitter(chain, oracle.address, stranger, A.DEV_KEY, quorum=1)  # estimation path raises
    with pytest.raises(ContractLogicError):
        sub_est.submit(PriceUpdate(u.price, u.sqrt_price_x96, u.timestamp + 10_001, u.last_move))
