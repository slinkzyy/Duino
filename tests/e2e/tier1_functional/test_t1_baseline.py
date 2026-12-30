"""Tier 1 Functional Tests — F1..F3 Baseline Repository, Integration & Builds (15 tests)."""

from __future__ import annotations

import subprocess
from pathlib import Path

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F1: Full Repository Backup & Baseline Hygiene (5 tests) ---

@e2e_test(id="T1-F01-01", tier=1, features=["F1"])
def test_f01_repo_is_valid_git_repository(repo_root: Path) -> None:
    res = subprocess.run(["git", "rev-parse", "--is-inside-work-tree"], cwd=repo_root, capture_output=True, text=True)
    assert res.returncode == 0 and res.stdout.strip() == "true"


@e2e_test(id="T1-F01-02", tier=1, features=["F1"])
def test_f01_project_docs_and_specs_present(repo_root: Path) -> None:
    for rel in ("PROJECT.md", "TEST_INFRA.md", "README.md", "docs/DECISIONS.md", "docs/SESSION_CONTEXT.md"):
        assert (repo_root / rel).is_file(), f"Missing {rel}"


@e2e_test(id="T1-F01-03", tier=1, features=["F1"])
def test_f01_sandbox_isolates_mutations_from_repo(sandbox: DuinoSandbox, repo_root: Path) -> None:
    p = sandbox.write_duino_sdl(name="isolated")
    assert p.exists()
    assert not str(p).startswith(str(repo_root))


@e2e_test(id="T1-F01-04", tier=1, features=["F1"])
def test_f01_git_log_contains_milestone_commits(repo_root: Path) -> None:
    res = subprocess.run(["git", "log", "-n", "20", "--oneline"], cwd=repo_root, capture_output=True, text=True)
    assert res.returncode == 0 and len(res.stdout.strip().splitlines()) >= 5


@e2e_test(id="T1-F01-05", tier=1, features=["F1"])
def test_f01_backup_directory_created_on_mount_flash(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mount = sandbox.create_fake_mount("CIRCUITPY", {"code.py": "print('hi')\n"})
    b = mocks.add_board("uno", serial="CPY001")
    mocks.add_mount(mount, label="CIRCUITPY", serial="CPY001", vendor_id=b["vendor_id"], model_id=b["model_id"])
    sandbox.write_duino_sdl(name="cpy_test", fqbn="arduino:avr:uno", hardware_id="cpy001")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes", "--json"])
    assert res.returncode == 0
    assert (sandbox.project_dir / "backups").is_dir()


# --- F2: Clean 12-file Integration & Module Layout (5 tests) ---

@e2e_test(id="T1-F02-01", tier=1, features=["F2"])
def test_f02_core_dlang_source_modules_exist(repo_root: Path) -> None:
    for rel in ("source/app.d", "source/builder.d", "source/project.d", "source/catalog.d", "source/detect.d", "runtime/duino.d"):
        assert (repo_root / rel).is_file(), f"Missing core module {rel}"


@e2e_test(id="T1-F02-02", tier=1, features=["F2"])
def test_f02_gui_cpp_and_qml_modules_exist(repo_root: Path) -> None:
    for rel in (
        "gui/duino-gui.pro",
        "gui/src/main.cpp",
        "gui/src/backend.cpp",
        "gui/src/theme.cpp",
        "gui/src/highlighter.cpp",
        "gui/src/completer.cpp",
        "gui/src/Main.qml",
    ):
        assert (repo_root / rel).is_file(), f"Missing GUI module {rel}"


@e2e_test(id="T1-F02-03", tier=1, features=["F2"])
def test_f02_ll2c_transpiler_script_valid_python(repo_root: Path) -> None:
    script = repo_root / "scripts" / "duino_ll2c.py"
    assert script.is_file()
    res = subprocess.run(["python3", "-m", "py_compile", str(script)], capture_output=True, text=True)
    assert res.returncode == 0, res.stderr


@e2e_test(id="T1-F02-04", tier=1, features=["F2"])
def test_f02_no_stray_five_second_countdown_in_cli(repo_root: Path) -> None:
    app_src = (repo_root / "source" / "app.d").read_text(encoding="utf-8")
    assert "countdown_seconds" not in app_src


@e2e_test(id="T1-F02-05", tier=1, features=["F2"])
def test_f02_obsidian_vault_index_links_core_notes(repo_root: Path) -> None:
    idx = (repo_root / "docs" / "00_INDEX.md").read_text(encoding="utf-8")
    for note in ("VISION_AND_MISSION", "DECISIONS", "SESSION_CONTEXT", "curate-duino-lib"):
        assert note in idx


# --- F3: Baseline CLI and GUI Builds (5 tests) ---

@e2e_test(id="T1-F03-01", tier=1, features=["F3"])
def test_f03_cli_binary_exists_and_executable(sandbox: DuinoSandbox) -> None:
    assert sandbox.duino_bin.is_file()
    assert sandbox.duino_bin.stat().st_mode & 0o111


@e2e_test(id="T1-F03-02", tier=1, features=["F3"])
def test_f03_gui_binary_exists_and_executable(sandbox: DuinoSandbox) -> None:
    assert sandbox.duino_gui_bin.is_file()
    assert sandbox.duino_gui_bin.stat().st_mode & 0o111


@e2e_test(id="T1-F03-03", tier=1, features=["F3"])
def test_f03_cli_help_runs_cleanly(cli: CliRunner) -> None:
    res = cli.run(["--help"]).assert_ok()
    assert "duino" in res.stdout.lower()


@e2e_test(id="T1-F03-04", tier=1, features=["F3"])
def test_f03_cli_detect_json_runs_cleanly(mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno")
    res = cli.run(["detect", "--json", "--quick"]).assert_ok()
    data = res.json()
    assert "boards" in data and len(data["boards"]) == 1


@e2e_test(id="T1-F03-05", tier=1, features=["F3"])
def test_f03_gui_starts_headless_without_qml_errors(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="gui_smoke")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run_gui(startup_wait_s=0.9)
    res.assert_no_qml_errors()
    assert res.terminated_cleanly or res.returncode == 0
