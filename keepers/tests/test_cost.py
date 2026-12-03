"""Cost arithmetic of the push-rule report."""

import pytest

from keepers.oracle_updater.cost import cost_table


def test_cost_table():
    counts = {"a": {"pushes": 1000}, "b": {"pushes": 10}}
    prices = {
        "base_fee_wei_median": 2_000_000,  # 0.002 gwei
        "priority_p50_wei_median": 1_000_000,
        "priority_p90_wei_median": 10_000_000,
        "l1_fee_wei_per_push": 50_000_000_000,  # 5e-8 ETH
    }
    t = cost_table(counts, gas=100_000, prices=prices, eth_usd=2000.0)
    per_push_p50 = (100_000 * 3_000_000 + 50_000_000_000) / 1e18 * 2000
    assert t["_per_push"]["usd_priority_p50"] == pytest.approx(per_push_p50, abs=1e-6)
    assert t["a"]["usd_per_day_priority_p50"] == pytest.approx(1000 * per_push_p50, abs=0.01)
    assert t["b"]["usd_per_day_priority_p90"] > t["b"]["usd_per_day_priority_p50"]
