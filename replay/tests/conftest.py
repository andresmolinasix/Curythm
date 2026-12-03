"""Run from the repo root: ``python -m pytest replay/tests``. No Hypothesis example database (nothing written to the
repo). Synthetic data only; the tests never read research or swap data."""

import os
import sys

from hypothesis import settings

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

settings.register_profile("h1", database=None, deadline=None)
settings.load_profile("h1")
