"""Duino E2E test framework package (pure Python 3 stdlib, zero pytest dependency)."""

from __future__ import annotations

import inspect
import unittest
from collections.abc import Callable, Sequence
from typing import Any, NoReturn, TypeVar

from .cli import CliResult, CliRunner
from .mocks import HardwareMockEnv
from .reporters import JsonReporter, TerminalReporter, TestRecord, TestSummary
from .sandbox import DuinoSandbox

VALID_TIERS: tuple[int, ...] = (1, 2, 3, 4)
VALID_FEATURES: tuple[str, ...] = tuple(f"F{i}" for i in range(1, 23))

SkipTest = unittest.SkipTest

_F = TypeVar("_F", bound=Callable[..., Any])


def skip_test(reason: str) -> NoReturn:
    """Skip the active E2E test cleanly under both `runner.py` and `pytest`."""
    raise SkipTest(reason)


def e2e_test(
    tier: int,
    features: Sequence[str],
    id: str,
    description: str = "",
) -> Callable[[_F], _F]:
    """Attach validated E2E metadata to a test function without wrapping its signature."""
    if not isinstance(tier, int) or isinstance(tier, bool) or tier not in VALID_TIERS:
        raise ValueError(f"Invalid tier {tier!r}; expected one of {VALID_TIERS}")
    if not isinstance(features, (list, tuple)) or len(features) == 0:
        raise ValueError("features must be a non-empty list or tuple of feature IDs (F1..F22)")
    invalid = [f for f in features if not isinstance(f, str) or f not in VALID_FEATURES]
    if invalid:
        raise ValueError(f"Invalid feature ID(s) {invalid!r}; valid: F1..F22")
    if not isinstance(id, str) or not id.strip():
        raise ValueError(f"Test id must be a non-empty string, got {id!r}")

    def decorator(fn: _F) -> _F:
        setattr(
            fn,
            "e2e_meta",
            {
                "tier": tier,
                "features": list(features),
                "id": id.strip(),
                "description": description or (inspect.getdoc(fn) or ""),
            },
        )
        return fn

    return decorator


__all__ = [
    "CliResult",
    "CliRunner",
    "DuinoSandbox",
    "HardwareMockEnv",
    "JsonReporter",
    "SkipTest",
    "TerminalReporter",
    "TestRecord",
    "TestSummary",
    "VALID_FEATURES",
    "VALID_TIERS",
    "e2e_test",
    "skip_test",
]
