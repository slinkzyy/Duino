"""Pytest integration and fixtures mirroring `runner.py` for `/usr/bin/pytest tests/e2e`."""

from __future__ import annotations

import sys
from collections.abc import Iterator
from pathlib import Path

import pytest

E2E_DIR = Path(__file__).resolve().parent
REPO_DIR = E2E_DIR.parent.parent

if str(E2E_DIR) not in sys.path:
    sys.path.insert(0, str(E2E_DIR))

from framework.cli import CliRunner
from framework.mocks import HardwareMockEnv
from framework.sandbox import DuinoSandbox


def pytest_configure(config: pytest.Config) -> None:
    config.addinivalue_line("markers", "tier1: Tier 1 nominal functional tests")
    config.addinivalue_line("markers", "tier2: Tier 2 boundary, corner, and error-injection tests")
    config.addinivalue_line("markers", "tier3: Tier 3 pairwise cross-feature integration tests")
    config.addinivalue_line("markers", "tier4: Tier 4 real-world end-to-end scenario tests")
    config.addinivalue_line("markers", "feature(name): Duino feature ID marker (F1..F22)")
    for i in range(1, 23):
        config.addinivalue_line("markers", f"F{i}: Duino feature F{i}")


def pytest_collection_modifyitems(
    config: pytest.Config,
    items: list[pytest.Item],
) -> None:
    for item in items:
        obj = getattr(item, "obj", None)
        meta = getattr(obj, "e2e_meta", None) if obj is not None else None
        if not isinstance(meta, dict):
            continue
        tier = meta.get("tier")
        if tier in (1, 2, 3, 4):
            item.add_marker(getattr(pytest.mark, f"tier{tier}"))
        for feat in meta.get("features", ()):
            item.add_marker(pytest.mark.feature(feat))
            item.add_marker(getattr(pytest.mark, feat))


@pytest.fixture(scope="session")
def repo_root() -> Path:
    return REPO_DIR


@pytest.fixture()
def sandbox(repo_root: Path) -> Iterator[DuinoSandbox]:
    with DuinoSandbox(repo_root=repo_root) as sb:
        yield sb


@pytest.fixture()
def mocks(sandbox: DuinoSandbox) -> HardwareMockEnv:
    return HardwareMockEnv(sandbox)


@pytest.fixture()
def cli(sandbox: DuinoSandbox, repo_root: Path) -> CliRunner:
    return CliRunner(sandbox, repo_root=repo_root)


@pytest.fixture()
def gui_env(request: pytest.FixtureRequest, sandbox: DuinoSandbox) -> dict[str, str]:
    if "mocks" in request.fixturenames:
        request.getfixturevalue("mocks")
    return sandbox.gui_env
