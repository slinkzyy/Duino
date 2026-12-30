"""Terminal and JSON reporters for the Duino E2E test suite (pure Python 3 stdlib)."""

from __future__ import annotations

import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal, TextIO


@dataclass(slots=True)
class TestRecord:
    """Result record for a single E2E test execution."""

    __test__ = False

    id: str
    name: str
    tier: int
    features: list[str]
    status: Literal["passed", "failed", "skipped"]
    duration_ms: float
    error: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "name": self.name,
            "tier": self.tier,
            "features": list(self.features),
            "status": self.status,
            "duration_ms": round(self.duration_ms, 3),
            "error": self.error,
        }


@dataclass(slots=True)
class TestSummary:
    """Aggregate summary for an E2E test run."""

    __test__ = False

    total: int
    passed: int
    failed: int
    skipped: int
    duration_ms: float

    def to_dict(self) -> dict[str, Any]:
        return {
            "total": self.total,
            "passed": self.passed,
            "failed": self.failed,
            "skipped": self.skipped,
            "duration_ms": round(self.duration_ms, 3),
        }


class JsonReporter:
    """Builds and writes structured JSON reports matching SCOPE.md schema."""

    @staticmethod
    def summarize(records: list[TestRecord], total_duration_ms: float) -> TestSummary:
        passed = sum(1 for r in records if r.status == "passed")
        failed = sum(1 for r in records if r.status == "failed")
        skipped = sum(1 for r in records if r.status == "skipped")
        return TestSummary(
            total=len(records),
            passed=passed,
            failed=failed,
            skipped=skipped,
            duration_ms=total_duration_ms,
        )

    @classmethod
    def build_report(
        cls,
        records: list[TestRecord],
        total_duration_ms: float,
    ) -> dict[str, Any]:
        summary = cls.summarize(records, total_duration_ms)
        return {
            "summary": summary.to_dict(),
            "tests": [r.to_dict() for r in records],
        }

    @classmethod
    def write(
        cls,
        path: str | Path,
        records: list[TestRecord],
        total_duration_ms: float,
    ) -> Path:
        out_path = Path(path)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        payload = cls.build_report(records, total_duration_ms)
        out_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
        return out_path


class TerminalReporter:
    """Human-readable terminal progress and summary reporter."""

    def __init__(self, verbose: bool = False, stream: TextIO | None = None) -> None:
        self.verbose = verbose
        self.stream: TextIO = stream if stream is not None else sys.stdout

    def start(
        self,
        total_discovered: int,
        tier_filter: str = "all",
        feature_filter: str | None = None,
    ) -> None:
        feat_str = feature_filter or "all"
        self.stream.write(
            f"=== Duino E2E Runner (tier={tier_filter}, feature={feat_str}, discovered={total_discovered}) ===\n"
        )
        self.stream.flush()

    def record(self, item: TestRecord, traceback_text: str | None = None) -> None:
        tag = {
            "passed": "PASS",
            "failed": "FAIL",
            "skipped": "SKIP",
        }[item.status]
        if self.verbose or item.status != "passed":
            feats = ",".join(item.features) if item.features else "-"
            line = f"[{tag}] {item.id} ({item.name}) [T{item.tier} {feats}] {item.duration_ms:.1f}ms\n"
            self.stream.write(line)
            if item.status == "failed" and self.verbose and traceback_text:
                for tb_line in traceback_text.rstrip().splitlines():
                    self.stream.write(f"       {tb_line}\n")
            elif item.status == "skipped" and self.verbose and item.error:
                self.stream.write(f"       reason: {item.error}\n")
        else:
            char = {"passed": ".", "failed": "F", "skipped": "s"}[item.status]
            self.stream.write(char)
        self.stream.flush()

    def finish(self, summary: TestSummary, records: list[TestRecord]) -> None:
        if not self.verbose and records:
            self.stream.write("\n")

        if summary.total == 0:
            self.stream.write("[WARN] No tests discovered.\n")

        failures = [r for r in records if r.status == "failed"]
        if failures:
            self.stream.write("\n--- Failures ---\n")
            for fail in failures:
                self.stream.write(f"FAIL {fail.id} ({fail.name}): {fail.error or 'unknown error'}\n")

        self.stream.write(
            f"Summary: total={summary.total} passed={summary.passed} "
            f"failed={summary.failed} skipped={summary.skipped} "
            f"duration={summary.duration_ms:.1f}ms\n"
        )
        self.stream.flush()
