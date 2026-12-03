"""Peak memory per day: Python heap (tracemalloc), Arrow's allocator, and the process working set.

* ``py_peak_bytes``: tracemalloc peak since the day started (reset per day).
* ``arrow_peak_bytes``: highest ``pyarrow.total_allocated_bytes()`` seen at the sample points (every swap batch and
  every 4,096 bars). Arrow's own ``max_memory()`` is process-wide and cannot be reset.
* ``rss_peak_bytes``: highest working set / RSS seen at the sample points during the day.
* ``process_peak_rss_bytes``: the process peak so far, ``max(OS peak, highest sampled RSS)``, so it is never below
  ``rss_peak_bytes``. The OS peak is ``PeakWorkingSetSize`` on Windows, ``VmHWM`` from ``/proc/self/status`` on Linux
  (``ru_maxrss`` as the fallback). On Linux the kernel updates the high-water mark lazily and counts pages
  differently from ``/proc/self/statm``, so a sample can exceed the reported OS peak (seen on CI); taking the max
  keeps the figure monotonic with the samples. With one day per process this is the day's peak.
"""

from __future__ import annotations

import os
import sys
import tracemalloc

import pyarrow as pa


def _rss() -> tuple[int, int]:
    """(current, peak) resident memory of this process in bytes; (0, 0) when unavailable."""
    if sys.platform == "win32":
        import ctypes
        from ctypes import wintypes

        class PMC(ctypes.Structure):
            _fields_ = [
                ("cb", wintypes.DWORD),
                ("PageFaultCount", wintypes.DWORD),
                ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t),
                ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t),
            ]

        pmc = PMC()
        pmc.cb = ctypes.sizeof(PMC)
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        fn = k32.K32GetProcessMemoryInfo
        fn.argtypes = [wintypes.HANDLE, ctypes.POINTER(PMC), wintypes.DWORD]
        fn.restype = wintypes.BOOL
        if fn(k32.GetCurrentProcess(), ctypes.byref(pmc), pmc.cb):
            return int(pmc.WorkingSetSize), int(pmc.PeakWorkingSetSize)
        return 0, 0
    try:
        cur = 0
        if os.path.exists("/proc/self/statm"):
            with open("/proc/self/statm") as f:
                cur = int(f.read().split()[1]) * os.sysconf("SC_PAGE_SIZE")
        peak = None
        if os.path.exists("/proc/self/status"):
            with open("/proc/self/status") as f:
                peak = vm_hwm_bytes(f.read())
        if peak is None:
            import resource

            peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
            peak *= 1 if sys.platform == "darwin" else 1024
        return cur, int(peak)
    except Exception:  # pragma: no cover - exotic platforms
        return 0, 0


def vm_hwm_bytes(status_text: str) -> int | None:
    """``VmHWM`` (peak resident set) from the text of ``/proc/self/status``, in bytes; None if absent."""
    for line in status_text.splitlines():
        if line.startswith("VmHWM:"):
            parts = line.split()
            unit = parts[2].lower() if len(parts) > 2 else "kb"
            return int(parts[1]) * {"kb": 1024, "mb": 1024**2, "gb": 1024**3}.get(unit, 1024)
    return None


class DayMemory:
    """Collects one day's peaks. Call ``start()``, ``sample()`` during the work, then ``finish()``."""

    def __init__(self, trace_python: bool = True):
        self.trace_python = trace_python
        self.arrow_peak = 0
        self.rss_peak = 0

    def start(self) -> None:
        if self.trace_python:
            if not tracemalloc.is_tracing():
                tracemalloc.start()
            tracemalloc.reset_peak()
        self.arrow_peak = pa.total_allocated_bytes()
        self.rss_peak = _rss()[0]

    def sample(self) -> None:
        self.arrow_peak = max(self.arrow_peak, pa.total_allocated_bytes())
        self.rss_peak = max(self.rss_peak, _rss()[0])

    def finish(self) -> dict:
        self.sample()
        py_peak = tracemalloc.get_traced_memory()[1] if self.trace_python and tracemalloc.is_tracing() else None
        cur, os_peak = _rss()
        self.rss_peak = max(self.rss_peak, cur)
        return {
            "arrow_peak_bytes": self.arrow_peak,
            "process_peak_rss_bytes": max(os_peak, self.rss_peak),
            "py_peak_bytes": py_peak,
            "rss_peak_bytes": self.rss_peak,
        }
