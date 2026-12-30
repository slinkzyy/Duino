"""Tier 2 Boundary & Error Injection Tests — F22 Advanced CLI Tools Boundaries (5 tests)."""

from __future__ import annotations

import time

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


@e2e_test(id="T2-F22-01", tier=2, features=["F22"])
def test_t2_f22_clean_when_no_build_dir_exists_succeeds_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="cln_empty", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["clean", "--json"]).assert_json_ok()
    assert data["cleaned"] is False


@e2e_test(id="T2-F22-02", tier=2, features=["F22"])
def test_t2_f22_clean_outside_project_fails_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    cli.run(["clean", "--json"]).assert_failed()


@e2e_test(id="T2-F22-03", tier=2, features=["F22"])
def test_t2_f22_info_outside_project_fails_with_json_error(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    res = cli.run(["info", "--json", "--quick"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F22-04", tier=2, features=["F22"])
def test_t2_f22_doctor_text_mode_runs_without_crash(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    res = cli.run(["doctor"])
    assert "duino" in (res.stdout + res.stderr).lower() or "check" in (res.stdout + res.stderr).lower() or "[OK]" in res.stdout


@e2e_test(id="T2-F22-05", tier=2, features=["F22"])
def test_t2_f22_monitor_handles_esp32_backtrace_line_without_crash(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    master_fd, slave_path = mocks.create_pty()
    mocks.add_board("esp32s3", port="/dev/ttyACM0", mac="AA:BB:CC:DD:EE:99", serial="AABBCCDDEE99", pty_slave=slave_path)
    sandbox.write_duino_sdl(name="bt_proj", fqbn="esp32:esp32:esp32s3", hardware_id="aa:bb:cc:dd:ee:99")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")

    proc = cli.spawn_monitor(["--timestamp"])
    time.sleep(0.4)
    mocks.write_pty(master_fd, "Backtrace: 0x42001234:0x3fce1000\r\n")
    time.sleep(0.4)
    proc.terminate()
    out, _ = proc.communicate(timeout=3.0)
    assert "Backtrace:" in out
