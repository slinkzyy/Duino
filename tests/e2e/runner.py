#!/usr/bin/env python3
"""Self-contained Python 3 stdlib E2E test runner for Duino."""

from __future__ import annotations

import argparse
import contextlib
import importlib.util
import inspect
import io
import json
import subprocess
import sys
import tempfile
import time
import traceback
import unittest
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

E2E_ROOT = Path(__file__).resolve().parent
REPO_ROOT = E2E_ROOT.parent.parent

if str(E2E_ROOT) not in sys.path:
    sys.path.insert(0, str(E2E_ROOT))

from framework import (
    VALID_FEATURES,
    CliRunner,
    DuinoSandbox,
    HardwareMockEnv,
    JsonReporter,
    SkipTest,
    TerminalReporter,
    TestRecord,
    e2e_test,
    skip_test,
)

TIER_DIRS: dict[int, str] = {
    1: "tier1_functional",
    2: "tier2_boundaries",
    3: "tier3_pairwise",
    4: "tier4_scenarios",
}


@dataclass(slots=True)
class DiscoveredTest:
    """Metadata and callable reference for a discovered E2E test function."""

    id: str
    name: str
    tier: int
    features: list[str]
    fn: Callable[..., Any]


def discover_tests(
    e2e_root: Path,
    tier_filter: str = "all",
    feature_filter: str | None = None,
) -> list[DiscoveredTest]:
    """Discover `test_*` functions under `tier*` directories without pytest."""
    discovered: list[DiscoveredTest] = []

    for tier, tier_dir_name in TIER_DIRS.items():
        if tier_filter != "all" and int(tier_filter) != tier:
            continue
        tier_path = e2e_root / tier_dir_name
        if not tier_path.is_dir():
            continue

        for file_path in sorted(tier_path.glob("test_*.py")):
            mod_name = f"duino_e2e.{tier_dir_name}.{file_path.stem}"
            spec = importlib.util.spec_from_file_location(mod_name, file_path)
            if spec is None or spec.loader is None:
                raise RuntimeError(f"Unable to load test module spec from {file_path}")
            mod = importlib.util.module_from_spec(spec)
            sys.modules[mod_name] = mod
            spec.loader.exec_module(mod)

            funcs = [
                obj
                for obj in vars(mod).values()
                if inspect.isfunction(obj)
                and obj.__module__ == mod.__name__
                and obj.__name__.startswith("test_")
            ]
            funcs.sort(key=lambda fn: fn.__code__.co_firstlineno)

            for fn in funcs:
                meta = getattr(fn, "e2e_meta", None)
                if isinstance(meta, dict):
                    test_id = str(meta.get("id", f"{file_path.stem}.{fn.__name__}"))
                    test_tier = int(meta.get("tier", tier))
                    features = list(meta.get("features", []))
                else:
                    test_id = f"{file_path.stem}.{fn.__name__}"
                    test_tier = tier
                    features = []

                if tier_filter != "all" and int(tier_filter) != test_tier:
                    continue
                if feature_filter is not None and feature_filter not in features:
                    continue

                rel_name = f"{tier_dir_name}/{file_path.name}::{fn.__name__}"
                discovered.append(
                    DiscoveredTest(
                        id=test_id,
                        name=rel_name,
                        tier=test_tier,
                        features=features,
                        fn=fn,
                    )
                )

    return discovered


def execute_test_callable(fn: Callable[..., Any], repo_root: Path) -> None:
    """Invoke a single E2E test function with signature-inspected sandbox fixtures."""
    sig = inspect.signature(fn)
    with contextlib.ExitStack() as stack:
        sandbox_obj: DuinoSandbox | None = None
        mocks_obj: HardwareMockEnv | None = None
        cli_obj: CliRunner | None = None

        def get_sandbox() -> DuinoSandbox:
            nonlocal sandbox_obj
            if sandbox_obj is None:
                sandbox_obj = stack.enter_context(DuinoSandbox(repo_root=repo_root))
            return sandbox_obj

        def get_mocks() -> HardwareMockEnv:
            nonlocal mocks_obj
            if mocks_obj is None:
                mocks_obj = HardwareMockEnv(get_sandbox())
            return mocks_obj

        def get_cli() -> CliRunner:
            nonlocal cli_obj
            if cli_obj is None:
                cli_obj = CliRunner(get_sandbox(), repo_root=repo_root)
            return cli_obj

        supported = {"repo_root", "sandbox", "mocks", "cli", "gui_env"}
        for param_name in sig.parameters:
            if param_name not in supported:
                raise KeyError(
                    f"Unknown E2E fixture parameter {param_name!r} in {fn.__name__}; "
                    f"supported: repo_root, sandbox, mocks, cli, gui_env"
                )

        # Resolve in deterministic dependency order so `mocks` always populates
        # `sandbox.env` before `gui_env` snapshots it.
        resolved: dict[str, Any] = {}
        for ordered_name in ("repo_root", "sandbox", "mocks", "cli", "gui_env"):
            if ordered_name not in sig.parameters:
                continue
            if ordered_name == "repo_root":
                resolved[ordered_name] = repo_root
            elif ordered_name == "sandbox":
                resolved[ordered_name] = get_sandbox()
            elif ordered_name == "mocks":
                resolved[ordered_name] = get_mocks()
            elif ordered_name == "cli":
                resolved[ordered_name] = get_cli()
            elif ordered_name == "gui_env":
                resolved[ordered_name] = get_sandbox().gui_env

        kwargs = {param_name: resolved[param_name] for param_name in sig.parameters}
        fn(**kwargs)


def run_suite(
    tier_filter: str = "all",
    feature_filter: str | None = None,
    json_report: Path | None = None,
    verbose: bool = False,
    fail_fast: bool = False,
    strict_nonempty: bool = False,
) -> int:
    """Discover and execute matching E2E tests, reporting results."""
    suite_start = time.monotonic()
    tests = discover_tests(E2E_ROOT, tier_filter=tier_filter, feature_filter=feature_filter)
    reporter = TerminalReporter(verbose=verbose)
    reporter.start(len(tests), tier_filter=tier_filter, feature_filter=feature_filter)

    records: list[TestRecord] = []
    for test in tests:
        t0 = time.monotonic()
        status: str = "passed"
        error_msg: str | None = None
        tb_text: str | None = None

        try:
            execute_test_callable(test.fn, REPO_ROOT)
        except unittest.SkipTest as exc:
            status = "skipped"
            error_msg = str(exc) or "skipped"
        except BaseException as exc:
            if type(exc).__name__ == "Skipped":
                status = "skipped"
                error_msg = str(exc) or "skipped"
            elif isinstance(exc, (KeyboardInterrupt, SystemExit)):
                raise
            else:
                status = "failed"
                tb_text = traceback.format_exc()
                error_msg = f"{type(exc).__name__}: {exc}"

        duration_ms = (time.monotonic() - t0) * 1000.0
        rec = TestRecord(
            id=test.id,
            name=test.name,
            tier=test.tier,
            features=test.features,
            status=status,  # type: ignore[arg-type]
            duration_ms=duration_ms,
            error=error_msg,
        )
        records.append(rec)
        reporter.record(rec, traceback_text=tb_text)

        if fail_fast and status == "failed":
            break

    total_duration_ms = (time.monotonic() - suite_start) * 1000.0
    summary = JsonReporter.summarize(records, total_duration_ms)
    reporter.finish(summary, records)

    if json_report is not None:
        JsonReporter.write(json_report, records, total_duration_ms)

    if summary.failed > 0:
        return 1
    if strict_nonempty and summary.total == 0:
        return 1
    return 0


def run_self_check(verbose: bool = False) -> int:
    """Execute genuine framework smoke checks in an isolated DuinoSandbox."""
    checks_passed = 0
    checks_failed = 0

    def step(label: str, fn: Callable[[], None]) -> None:
        nonlocal checks_passed, checks_failed
        t0 = time.monotonic()
        try:
            fn()
            dt = (time.monotonic() - t0) * 1000.0
            checks_passed += 1
            if verbose:
                print(f"[PASS] self-check: {label} ({dt:.1f}ms)")
        except Exception as exc:
            dt = (time.monotonic() - t0) * 1000.0
            checks_failed += 1
            print(f"[FAIL] self-check: {label} ({dt:.1f}ms) -> {type(exc).__name__}: {exc}")
            if verbose:
                traceback.print_exc()

    print("=== Duino E2E Framework Self-Check ===")

    def check_decorator_and_skip() -> None:
        @e2e_test(tier=1, features=["F1", "F3"], id="SELF_DECORATOR")
        def sample_fn(sandbox, cli, mocks, repo_root, gui_env):
            """Docstring check."""
            skip_test("expected skip")

        assert sample_fn.e2e_meta["tier"] == 1
        assert sample_fn.e2e_meta["features"] == ["F1", "F3"]
        assert sample_fn.e2e_meta["id"] == "SELF_DECORATOR"
        assert sample_fn.e2e_meta["description"] == "Docstring check."
        params = list(inspect.signature(sample_fn).parameters.keys())
        assert params == ["sandbox", "cli", "mocks", "repo_root", "gui_env"], params
        try:
            execute_test_callable(sample_fn, REPO_ROOT)
            raise AssertionError("Expected SkipTest to be raised")
        except SkipTest as exc:
            assert "expected skip" in str(exc)

    step("decorator & fixture signature & SkipTest", check_decorator_and_skip)

    with DuinoSandbox(repo_root=REPO_ROOT) as sandbox:
        mocks = HardwareMockEnv(sandbox)
        cli = CliRunner(sandbox, repo_root=REPO_ROOT)

        def check_sandbox_isolation() -> None:
            assert sandbox.env["HOME"] == str(sandbox.home_dir)
            assert sandbox.env["XDG_CONFIG_HOME"] == str(sandbox.config_dir)
            assert sandbox.env["DUINO_HOME"] == str(REPO_ROOT)
            assert sandbox.env["PATH"].startswith(str(sandbox.mock_bin_dir) + ":")
            g_env = sandbox.gui_env
            assert g_env["QT_QPA_PLATFORM"] == "offscreen"
            assert g_env["QT_QPA_PLATFORMTHEME"] == ""
            assert g_env["QT_IM_MODULE"] == ""
            for forbidden in ("HYPRLAND_INSTANCE_SIGNATURE", "DISPLAY", "WAYLAND_DISPLAY"):
                assert forbidden not in g_env

        step("DuinoSandbox env & gui_env isolation", check_sandbox_isolation)

        def check_duino_catalog() -> None:
            res = cli.run(["catalog", "--json", "--search", "uno"])
            data = res.assert_json_ok()
            boards = data.get("boards", [])
            assert any(b.get("fqbn") == "arduino:avr:uno" for b in boards), boards
            calls = mocks.get_calls("arduino-cli")
            assert any("listall" in c["argv"] for c in calls), calls

        step("real bin/duino catalog --json + mocked arduino-cli", check_duino_catalog)

        def check_duino_avr_build() -> None:
            mocks.clear_calls()
            mocks.set_flash_metrics(
                fqbn="arduino:avr:uno",
                flash_bytes=1842,
                flash_max=32256,
                ram_bytes=192,
                ram_max=2048,
            )
            sandbox.write_duino_sdl(
                name="selfcheck-blink",
                board_name="Arduino Uno",
                fqbn="arduino:avr:uno",
                hardware_id="any",
                port="auto",
                source="source/sketch.d",
            )
            sandbox.write_sketch(
                """module sketch;
import duino;
@nogc nothrow:
auto led = pin(13);
void setup() { led.output; }
void loop() { if (every(500.ms)) { led.toggle; } }
mixin DuinoMain;
"""
            )
            res = cli.run(["build", "--json"], timeout_s=60.0)
            data = res.assert_json_ok()
            assert data.get("stage") == "done", data
            assert (sandbox.project_dir / ".build" / "sketch" / "duino_app.S").exists()
            assert (sandbox.project_dir / ".build" / "sketch" / "sketch.ino").exists()
            assert "Sketch uses 1842 bytes" in data.get("log", ""), data
            compile_calls = [
                c for c in mocks.get_calls("arduino-cli") if "compile" in c["argv"]
            ]
            assert len(compile_calls) == 1, compile_calls

        step("real bin/duino build --json (real ldc2 + mocked arduino-cli)", check_duino_avr_build)

        def check_pty_and_monitor() -> None:
            master_fd, slave_path = mocks.create_pty()
            mon_dir = sandbox.root / "pty_proj"
            sandbox.write_duino_sdl(
                name="pty-test",
                board_name="Arduino Uno",
                fqbn="arduino:avr:uno",
                hardware_id="any",
                port=slave_path,
                target_dir=mon_dir,
            )
            proc = cli.spawn_monitor(cwd=mon_dir)
            try:
                time.sleep(0.35)
                mocks.write_pty(master_fd, "HELLO_FROM_PTY\r\n")
                time.sleep(0.25)
                stdout, stderr = proc.communicate(input="q\n", timeout=5.0)
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.communicate()
                mocks.close_pty(master_fd)
            assert proc.returncode == 0, f"rc={proc.returncode} out={stdout!r} err={stderr!r}"
            assert "HELLO_FROM_PTY" in stdout, f"Missing PTY payload in stdout={stdout!r}"

        step("virtual PTY + real bin/duino monitor roundtrip", check_pty_and_monitor)

        def check_bare_git_repo() -> None:
            mocks.clear_calls()
            bare_repo = mocks.create_bare_git_repo("SelfCheckLib", tag="v1.0.0")
            assert bare_repo.exists()
            res = subprocess.run(
                ["git", "ls-remote", str(bare_repo)],
                env=sandbox.env,
                capture_output=True,
                text=True,
                check=True,
            )
            assert "refs/tags/v1.0.0" in res.stdout, res.stdout
            assert len(mocks.get_calls("git")) >= 1

        step("local bare git repo + git shim", check_bare_git_repo)

        def check_board_detect_lock_flash() -> None:
            hw_dir = sandbox.root / "hw_proj"
            sandbox.write_duino_sdl(
                name="selfcheck-hw",
                board_name="ESP32-S3 DevKitC-1",
                fqbn="esp32:esp32:esp32s3:CDCOnBoot=cdc",
                hardware_id="any",
                port="auto",
                source="source/sketch.d",
                target_dir=hw_dir,
            )
            sandbox.write_sketch(
                """module sketch;
import duino;
@nogc nothrow:
auto led = pin(2);
void setup() { led.output; }
void loop() { if (every(500.ms)) { led.toggle; } }
mixin DuinoMain;
""",
                target_dir=hw_dir,
            )

            mocks.connect_board("esp32s3")
            mocks.clear_calls()

            det_data = cli.run(["detect", "--json"], cwd=hw_dir).assert_ok().json()
            boards = det_data.get("boards", [])
            assert len(boards) == 1, det_data
            assert boards[0]["port"] == "/dev/ttyACM0", boards[0]
            assert boards[0]["mac"] == "02:00:00:00:00:02", boards[0]
            assert len(mocks.get_calls("udevadm")) >= 1
            assert any("board" in c["argv"] and "list" in c["argv"] for c in mocks.get_calls("arduino-cli"))
            assert len(mocks.get_calls("esptool")) >= 1

            lock_data = cli.run(["lock", "--json"], cwd=hw_dir).assert_json_ok()
            assert lock_data["hardware_id"] == "02:00:00:00:00:02", lock_data

            mocks.clear_calls()
            flash_data = cli.run(["flash", "--json"], cwd=hw_dir, timeout_s=60.0).assert_json_ok()
            assert flash_data["stage"] == "done", flash_data
            assert any("upload" in c["argv"] for c in mocks.get_calls("arduino-cli"))

            mocks.inject_failure("arduino-cli", "upload", returncode=1, stderr="mock upload failure")
            try:
                err_data = cli.run(["flash", "--json"], cwd=hw_dir, timeout_s=60.0).assert_json_error(
                    stage="upload"
                )
                assert err_data["ok"] is False
            finally:
                mocks.clear_failures()

            mocks.disconnect_all()
            det_after = cli.run(["detect", "--json"], cwd=hw_dir).assert_ok().json()
            assert det_after.get("boards") == [], det_after

        step(
            "virtual /dev LD_PRELOAD connect_board -> detect -> lock -> flash -> disconnect",
            check_board_detect_lock_flash,
        )

        def check_gui_offscreen() -> None:
            mocks.clear_calls()
            gui_res = cli.run_gui(
                args=[str(sandbox.project_dir)],
                startup_wait_s=1.2,
                terminate_timeout_s=2.0,
            )
            assert gui_res.terminated_cleanly, (
                f"GUI exited early or hung: rc={gui_res.returncode} "
                f"out={gui_res.stdout!r} err={gui_res.stderr!r}"
            )
            gui_res.assert_no_qml_errors()
            qml_cache = sandbox.cache_dir / "duino-gui"
            assert qml_cache.exists(), f"Expected QML cache directory at {qml_cache}"

        step("real gui/build/duino-gui offscreen launch", check_gui_offscreen)

        def check_reporters() -> None:
            buf = io.StringIO()
            term = TerminalReporter(verbose=True, stream=buf)
            recs = [
                TestRecord(
                    id="T1_SELF_01",
                    name="self/test_smoke.py::test_one",
                    tier=1,
                    features=["F1"],
                    status="passed",
                    duration_ms=12.5,
                )
            ]
            term.start(1, tier_filter="1", feature_filter="F1")
            term.record(recs[0])
            summary = JsonReporter.summarize(recs, 12.5)
            term.finish(summary, recs)
            assert "PASS" in buf.getvalue()
            report_path = sandbox.root / "self_report.json"
            JsonReporter.write(report_path, recs, 12.5)
            loaded = json.loads(report_path.read_text(encoding="utf-8"))
            assert loaded["summary"] == {
                "total": 1,
                "passed": 1,
                "failed": 0,
                "skipped": 0,
                "duration_ms": 12.5,
            }
            assert len(loaded["tests"]) == 1
            assert set(loaded["tests"][0].keys()) == {
                "id",
                "name",
                "tier",
                "features",
                "status",
                "duration_ms",
                "error",
            }

        step("TerminalReporter & JsonReporter schema", check_reporters)

    print(f"Self-check summary: passed={checks_passed} failed={checks_failed}")
    return 0 if checks_failed == 0 else 1


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="runner.py",
        description="Self-contained E2E test runner for Duino (Python 3 stdlib).",
    )
    parser.add_argument(
        "--tier",
        choices=["1", "2", "3", "4", "all"],
        default="all",
        help="Filter tests by tier (default: all)",
    )
    parser.add_argument(
        "--feature",
        choices=list(VALID_FEATURES),
        default=None,
        help="Filter tests by feature ID (F1..F22)",
    )
    parser.add_argument(
        "--json-report",
        type=Path,
        default=None,
        help="Write structured JSON report to this file path",
    )
    parser.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="Print per-test status and tracebacks",
    )
    parser.add_argument(
        "-x",
        "--fail-fast",
        action="store_true",
        help="Stop immediately after the first failing test",
    )
    parser.add_argument(
        "--strict-nonempty",
        action="store_true",
        help="Exit non-zero if 0 tests are discovered",
    )
    parser.add_argument(
        "--self-check",
        action="store_true",
        help="Run built-in end-to-end framework smoke verification",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    if args.self_check:
        return run_self_check(verbose=args.verbose)

    return run_suite(
        tier_filter=args.tier,
        feature_filter=args.feature,
        json_report=args.json_report,
        verbose=args.verbose,
        fail_fast=args.fail_fast,
        strict_nonempty=args.strict_nonempty,
    )


if __name__ == "__main__":
    sys.exit(main())
