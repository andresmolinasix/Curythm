"""Run from the repo root: ``python -m pytest keepers/tests``. No Hypothesis example database (nothing written to the repo)."""

from hypothesis import settings

settings.register_profile("g1", database=None, deadline=None)
settings.load_profile("g1")
