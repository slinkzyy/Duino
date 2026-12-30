"""Tier 1 Functional Tests — F22 Advanced CLI Developer Tools (5 tests)."""

from __future__ import annotations

import time

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


@e2e_test(id="T1-F22-01", tier=1, features=["F22"])
def test_f22_clean_removes_build_directory(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="cln_proj", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build").is_dir()
    data = cli.run(["clean", "--json"]).assert_json_ok()
    assert data["cleaned"] is True
    assert not (sandbox.project_dir / ".build").exists()


@e2e_test(id="T1-F22-02", tier=1, features=["F22"])
def test_f22_info_json_reports_project_libs_and_status(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="INFO_UNO_1")
    sandbox.write_duino_sdl(name="info_proj", fqbn="arduino:avr:uno", hardware_id="info_uno_1")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    data = cli.run(["info", "--json", "--quick"]).assert_json_ok()
    assert data["project"]["name"] == "info_proj"
    assert data["locked"] is True
    assert data["library_count"] >= 1


@e2e_test(id="T1-F22-03", tier=1, features=["F22"])
def test_f22_doctor_json_returns_structured_checks(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    res = cli.run(["doctor", "--json"])
    data = res.json()
    assert "checks" in data and isinstance(data["checks"], list) and len(data["checks"]) >= 3
    for chk in data["checks"]:
        for k in ("id", "name", "status", "detail"):
            assert k in chk


@e2e_test(id="T1-F22-04", tier=1, features=["F22"])
def test_f22_monitor_timestamp_and_log_over_virtual_pty(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    master_fd, slave_path = mocks.create_pty()
    mocks.add_board("uno", port="/dev/ttyACM0", serial="MON_PTY_1", pty_slave=slave_path)
    sandbox.write_duino_sdl(name="mon_proj", fqbn="arduino:avr:uno", hardware_id="mon_pty_1")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")

    log_file = sandbox.project_dir / "serial.log"
    proc = cli.spawn_monitor(["--timestamp", "--log", str(log_file)])
    time.sleep(0.4)
    mocks.write_pty(master_fd, "Hello From Virtual Board\r\n")
    time.sleep(0.4)
    proc.terminate()
    out, _ = proc.communicate(timeout=3.0)
    assert "Hello From Virtual Board" in out or (log_file.is_file() and "Hello From Virtual Board" in log_file.read_text(encoding="utf-8"))
    assert log_file.is_file()


@e2e_test(id="T1-F22-05", tier=1, features=["F22"])
def test_f22_set_fqbn_updates_project_json_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_json({"name": "fqbn_j", "fqbn": "esp32:esp32:esp32", "hardware_id": "any", "source": "source/sketch.d"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["set-fqbn", "esp32:esp32:esp32:PartitionScheme=huge_app", "--json"]).assert_json_ok()
    assert data["fqbn"] == "esp32:esp32:esp32:PartitionScheme=huge_app"
