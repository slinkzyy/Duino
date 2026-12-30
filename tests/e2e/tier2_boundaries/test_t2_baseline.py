"""Tier 2 Boundary & Error Injection Tests — F1..F3 Baseline & Build Boundaries (15 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F1 Boundaries (5 tests) ---

@e2e_test(id="T2-F01-01", tier=2, features=["F1"])
def test_t2_f01_empty_dir_status_reports_not_loaded(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    data = cli.run(["status", "--json", "--quick"]).json()
    assert data["loaded"] is False


@e2e_test(id="T2-F01-02", tier=2, features=["F1"])
def test_t2_f01_no_project_bare_duino_exits_cleanly_with_message(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    res = cli.run([])
    assert "duino init" in (res.stdout + res.stderr).lower()


@e2e_test(id="T2-F01-03", tier=2, features=["F1"])
def test_t2_f01_backup_handles_empty_mount_without_crash(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mount = sandbox.create_fake_mount("CIRCUITPY", {})
    b = mocks.add_board("uno", serial="EMPTY_MNT")
    mocks.add_mount(mount, label="CIRCUITPY", serial="EMPTY_MNT", vendor_id=b["vendor_id"], model_id=b["model_id"])
    sandbox.write_duino_sdl(name="empty_mnt", fqbn="arduino:avr:uno", hardware_id="empty_mnt")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["flash", "--yes", "--json"]).assert_json_ok()


@e2e_test(id="T2-F01-04", tier=2, features=["F1"])
def test_t2_f01_init_into_nested_nonexistent_path_creates_parents(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="NEST_1")
    target = sandbox.root / "deep" / "nested" / "proj"
    cli.run(["init", str(target), "--port", "/dev/ttyACM0", "--json"]).assert_json_ok()
    assert (target / "duino.sdl").is_file()


@e2e_test(id="T2-F01-05", tier=2, features=["F1"])
def test_t2_f01_sandbox_cleanup_preserves_tmp_last_init(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="TMP_INIT")
    target = sandbox.root / "tmp_init_proj"
    cli.run(["init", str(target), "--port", "/dev/ttyACM0", "--json"]).assert_json_ok()
    assert sandbox.read_last_init_dir() == str(target)


# --- F2 Boundaries (5 tests) ---

@e2e_test(id="T2-F02-01", tier=2, features=["F2"])
def test_t2_f02_unknown_subcommand_returns_nonzero(cli: CliRunner) -> None:
    cli.run(["nonexistent-subcommand-xyz"]).assert_failed()


@e2e_test(id="T2-F02-02", tier=2, features=["F2"])
def test_t2_f02_build_in_empty_directory_fails_with_json_error(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    res = cli.run(["build", "--json"]).assert_failed()
    data = res.assert_json_error()
    assert data["ok"] is False


@e2e_test(id="T2-F02-03", tier=2, features=["F2"])
def test_t2_f02_flash_in_empty_directory_fails_with_json_error(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    res = cli.run(["flash", "--yes", "--json"]).assert_failed()
    data = res.assert_json_error()
    assert data["ok"] is False


@e2e_test(id="T2-F02-04", tier=2, features=["F2"])
def test_t2_f02_build_with_missing_source_file_fails_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="no_src", source="source/does_not_exist.d")
    res = cli.run(["build", "--json"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F02-05", tier=2, features=["F2"])
def test_t2_f02_detect_with_zero_boards_returns_empty_list(mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["detect", "--json", "--quick"]).assert_ok().json()
    assert data["boards"] == []


# --- F3 Boundaries (5 tests) ---

@e2e_test(id="T2-F03-01", tier=2, features=["F3"])
def test_t2_f03_gui_launches_with_empty_project_dir(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F03-02", tier=2, features=["F3"])
def test_t2_f03_gui_launches_with_nonexistent_dir_arg(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    cli.run_gui(args=[str(sandbox.root / "no_such_dir")], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F03-03", tier=2, features=["F3"])
def test_t2_f03_build_handles_injected_arduino_cli_failure(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.inject_failure("arduino-cli", "compile", returncode=1, stderr="mock linker failure")
    sandbox.write_duino_sdl(name="fail_cli", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_failed()
    res.assert_json_error(stage="compile_arduino")


@e2e_test(id="T2-F03-04", tier=2, features=["F3"])
def test_t2_f03_flash_handles_injected_upload_failure(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="UP_FAIL_1")
    mocks.inject_failure("arduino-cli", "upload", returncode=1, stderr="avrdude: stk500_recv() not responding")
    sandbox.write_duino_sdl(name="fail_up", fqbn="arduino:avr:uno", hardware_id="up_fail_1")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes", "--json"]).assert_failed()
    res.assert_json_error(stage="upload")


@e2e_test(id="T2-F03-05", tier=2, features=["F3"])
def test_t2_f03_build_handles_injected_core_install_failure(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_installed_cores([])
    mocks.inject_failure("arduino-cli", "core", returncode=1, stderr="network unreachable")
    sandbox.write_duino_sdl(name="fail_core", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_failed()
    res.assert_json_error(stage="core")
