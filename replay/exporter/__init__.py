"""H1 exporter: swap Parquet + Binance 1 s klines → ordered replay fixtures (one file per day) and a manifest.

Modules:

* ``swaps``: streams the swaps of a time range from a Parquet file, in bounded batches, one forward pass.
* ``blocks``: Base block-time segments fitted from the swaps' own (block, timestamp) pairs.
* ``events``: oracle-update and swap records, their JSON encoding, and the ordered merge.
* ``writer``: deterministic gzip JSONL day files and plain-JSON chunks for ``vm.parseJson``.
* ``gaps``: gap counting on the 1 s grid.
* ``manifest``: source checksums and the deterministic manifest.
* ``memory``: per-day peak memory (Python heap, Arrow pool, process RSS).
"""

FORMAT_VERSION = 1
