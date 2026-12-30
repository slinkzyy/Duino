"""Duino E2E test suite package."""

from pathlib import Path

E2E_ROOT: Path = Path(__file__).resolve().parent
REPO_ROOT: Path = E2E_ROOT.parent.parent

__all__ = ["E2E_ROOT", "REPO_ROOT"]
