"""SwapStream: only the range is returned, out-of-range row groups are not read, batches stay bounded, the scan stops
at the end of the range, and unordered files fail loudly."""

import os

import pytest
from hypothesis import given
from hypothesis import strategies as st

from replay.exporter.swaps import SwapStream
from replay.tests.synth import make_swap, swaps_2s, write_parquet

DAY = 86_400


def three_days(n_per_day=60):
    # 2 s segment around 2026-09: blocks chosen so the ts spread covers three days.
    base_block = 50_842_059
    step = DAY // 2 // n_per_day  # blocks between swaps so that n_per_day swaps span one day
    return swaps_2s(base_block, 3 * n_per_day, step=step)


def day_bounds(swaps, k, n_per_day=60):
    t0 = swaps[0].ts - swaps[0].ts % DAY
    return t0 + k * DAY, t0 + (k + 1) * DAY


def test_selects_exactly_the_range_and_skips_row_groups(tmp_path):
    sw = three_days()
    p = str(tmp_path / "s.parquet")
    write_parquet(p, sw, row_group_size=25)
    lo, hi = day_bounds(sw, 1)
    s = SwapStream(p, lo, hi, batch_size=7)
    got = list(s)
    assert got == [x for x in sw if lo <= x.ts < hi]
    assert s.stats.row_groups_total == 8
    assert s.stats.row_groups_skipped  # groups entirely outside the day are never decoded
    assert s.stats.row_groups_read + len(s.stats.row_groups_skipped) == s.stats.row_groups_total
    assert s.stats.rows_scanned < len(sw)


def test_single_row_group_streams_in_bounded_batches_and_stops_early(tmp_path):
    sw = three_days(n_per_day=500)
    p = str(tmp_path / "one.parquet")
    write_parquet(p, sw)  # one row group, like base_030
    lo, hi = day_bounds(sw, 0, 500)
    s = SwapStream(p, lo, hi, batch_size=64, buffer_size=4096)
    got = list(s)
    assert got == [x for x in sw if lo <= x.ts < hi]
    assert s.stats.row_groups_total == 1 and s.stats.row_groups_read == 1
    assert s.stats.max_batch_rows <= 64
    assert s.stats.stopped_early
    assert s.stats.rows_scanned < len(sw)  # never decodes the later days
    # Only the first pages of each column chunk and the footer are touched, not the later days' pages.
    assert 0 < s.stats.distinct_bytes < os.path.getsize(p)
    assert s.stats.bytes_read >= s.stats.distinct_bytes


def test_integer_timestamp_column(tmp_path):
    sw = three_days()
    p = str(tmp_path / "i.parquet")
    write_parquet(p, sw, int_ts=True)
    lo, hi = day_bounds(sw, 2)
    assert list(SwapStream(p, lo, hi)) == [x for x in sw if lo <= x.ts < hi]


def test_range_without_swaps_is_empty(tmp_path):
    sw = three_days()
    p = str(tmp_path / "e.parquet")
    write_parquet(p, sw, row_group_size=10)
    s = SwapStream(p, sw[-1].ts + 10 * DAY, sw[-1].ts + 11 * DAY)
    assert list(s) == []
    assert s.stats.row_groups_read == 0


def test_decreasing_timestamps_fail_loudly(tmp_path):
    sw = three_days()
    bad = sw[:10] + [make_swap(sw[10].block, 10, sw[0].ts - 5)] + sw[11:]
    p = str(tmp_path / "bad.parquet")
    write_parquet(p, bad)
    with pytest.raises(ValueError, match="timestamps decrease"):
        list(SwapStream(p, sw[0].ts, sw[-1].ts + 1, batch_size=1000))


def test_decreasing_timestamps_across_batches_fail_loudly(tmp_path):
    sw = three_days()
    bad = sw[:10] + [make_swap(sw[10].block, 10, sw[0].ts - 5)] + sw[11:]
    p = str(tmp_path / "bad2.parquet")
    write_parquet(p, bad)
    with pytest.raises(ValueError, match="timestamps decrease"):
        list(SwapStream(p, sw[0].ts, sw[-1].ts + 1, batch_size=10))


def test_duplicate_block_log_index_fails_loudly(tmp_path):
    sw = three_days()
    bad = sw[:5] + [sw[4]] + sw[5:]
    p = str(tmp_path / "dup.parquet")
    write_parquet(p, bad)
    with pytest.raises(ValueError, match="not increasing"):
        list(SwapStream(p, sw[0].ts, sw[-1].ts + 1))


def test_bad_arguments():
    with pytest.raises(ValueError):
        SwapStream(__file__, 10, 10)
    with pytest.raises(ValueError):
        SwapStream(__file__, 10, 11, batch_size=0)


@given(
    gaps=st.lists(st.integers(min_value=0, max_value=4), min_size=1, max_size=120),
    a=st.integers(min_value=0, max_value=300),
    width=st.integers(min_value=1, max_value=300),
    batch=st.integers(min_value=1, max_value=50),
    rg=st.integers(min_value=1, max_value=60),
)
def test_fuzz_equals_brute_force_filter(tmp_path_factory, gaps, a, width, batch, rg):
    sw, b, li = [], 50_000_000, 0
    for i, g in enumerate(gaps):
        if g:
            b += g
            li = 0
        sw.append(make_swap(b, li, (2000 * b + 1_686_789_347_000) // 1000, i))
        li += 1
    p = str(tmp_path_factory.mktemp("fz") / "f.parquet")
    write_parquet(p, sw, row_group_size=rg)
    lo = sw[0].ts + a - 50
    s = SwapStream(p, lo, lo + width, batch_size=batch)
    assert list(s) == [x for x in sw if lo <= x.ts < lo + width]
    assert s.stats.max_batch_rows <= batch
