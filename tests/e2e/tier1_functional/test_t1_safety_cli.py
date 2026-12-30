"""Tier 1 Functional Tests — F4..F6 Board Locking, Multi-Format Config & Flash Safety Interlock (15 tests)."""

from __future__ import annotations

import json

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F4: MAC Address Board Locking CLI (5 tests) ---

@e2e_test(id="T1-F04-01", tier=1, features=["F4"])
def test_f04_lock_single_connected_esp32_by_mac(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32s3", mac="02:00:00:00:00:02")
    sandbox.write_duino_sdl(name="s3_lock", fqbn="esp32:esp32:esp32s3", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "--json"]).assert_json_ok()
    assert res["hardware_id"].lower() == "02:00:00:00:00:02"
    assert "02:00:00:00:00:02" in (sandbox.project_dir / "duino.sdl").read_text(encoding="utf-8").lower()


@e2e_test(id="T1-F04-02", tier=1, features=["F4"])
def test_f04_lock_by_explicit_port_when_multiple_boards(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", port="/dev/ttyACM0", serial="UNO111")
    mocks.add_board("esp32s3", port="/dev/ttyACM1", mac="AA:BB:CC:DD:EE:01", serial="AABBCCDDEE01")
    sandbox.write_duino_sdl(name="multi_lock", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "/dev/ttyACM1", "--json"]).assert_json_ok()
    assert res["hardware_id"].lower() == "aa:bb:cc:dd:ee:01"


@e2e_test(id="T1-F04-03", tier=1, features=["F4"])
def test_f04_lock_by_explicit_mac_normalizes_separators(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32s3", port="/dev/ttyACM0", mac="AA:BB:CC:11:22:33", serial="AABBCC112233")
    sandbox.write_duino_sdl(name="mac_norm", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "AA-BB-CC-11-22-33", "--json"]).assert_json_ok()
    assert res["hardware_id"].lower() == "aa:bb:cc:11:22:33"


@e2e_test(id="T1-F04-04", tier=1, features=["F4"])
def test_f04_lock_by_serial_on_avr_uno(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", port="/dev/ttyACM0", serial="00112233445566778899")
    sandbox.write_duino_sdl(name="uno_lock", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "00112233445566778899", "--json"]).assert_json_ok()
    assert res["hardware_id"].lower() == "00112233445566778899"


@e2e_test(id="T1-F04-05", tier=1, features=["F4"])
def test_f04_unlock_resets_hardware_id_to_any(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="unlock_me", hardware_id="02:00:00:00:00:02", port="/dev/ttyACM0")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["unlock", "--json"]).assert_json_ok()
    assert res["hardware_id"] == "any"
    assert 'hardware_id "any"' in (sandbox.project_dir / "duino.sdl").read_text(encoding="utf-8")


# --- F5: Multi-format Project Config (5 tests) ---

@e2e_test(id="T1-F05-01", tier=1, features=["F5"])
def test_f05_load_duino_sdl_via_status_json(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="SDL001")
    sandbox.write_duino_sdl(name="sdl_proj", fqbn="arduino:avr:uno", hardware_id="sdl001", baud=9600)
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["loaded"] is True
    assert data["project"]["name"] == "sdl_proj"
    assert data["project"]["baud"] == 9600


@e2e_test(id="T1-F05-02", tier=1, features=["F5"])
def test_f05_load_duino_json_via_status_json(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32c3", mac="02:00:00:00:00:03", serial="020000000003")
    sandbox.write_duino_json({
        "name": "json_proj",
        "board_name": "ESP32-C3 Mini",
        "fqbn": "esp32:esp32:esp32c3:CDCOnBoot=cdc",
        "hardware_id": "02:00:00:00:00:03",
        "port": "auto",
        "source": "source/sketch.d",
        "baud": 115200,
    })
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["loaded"] is True
    assert data["project"]["name"] == "json_proj"
    assert data["fqbn"].startswith("esp32:esp32:esp32c3")


@e2e_test(id="T1-F05-03", tier=1, features=["F5"])
def test_f05_load_inline_sketch_header_config(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="INLINE77")
    sandbox.write_inline_sketch(
        "import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n",
        metadata={
            "name": "inline_proj",
            "fqbn": "arduino:avr:uno",
            "hardware_id": "inline77",
            "baud": 57600,
        },
    )
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["loaded"] is True
    assert data["project"]["name"] == "inline_proj"
    assert data["hardware_id"].lower() == "inline77"


@e2e_test(id="T1-F05-04", tier=1, features=["F5"])
def test_f05_lock_persists_in_duino_json_format(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="JSONLOCK99")
    sandbox.write_duino_json({
        "name": "jlock",
        "fqbn": "arduino:avr:uno",
        "hardware_id": "any",
        "source": "source/sketch.d",
    })
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lock", "--json"]).assert_json_ok()
    saved = json.loads((sandbox.project_dir / "duino.json").read_text(encoding="utf-8"))
    assert saved["hardware_id"].lower() == "jsonlock99"


@e2e_test(id="T1-F05-05", tier=1, features=["F5"])
def test_f05_lock_persists_in_inline_sketch_header(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="INLINELOCK55")
    sketch = sandbox.write_inline_sketch(
        "import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n",
        metadata={"name": "inlock", "fqbn": "arduino:avr:uno", "hardware_id": "any"},
    )
    cli.run(["lock", "--json"]).assert_json_ok()
    assert "inlinelock55" in sketch.read_text(encoding="utf-8").lower()


# --- F6: Flash Safety Interlock (5 tests) ---

@e2e_test(id="T1-F06-01", tier=1, features=["F6"])
def test_f06_flash_succeeds_when_locked_mac_matches(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32c3", mac="02:00:00:00:00:03", serial="020000000003")
    sandbox.write_duino_sdl(name="c3_ok", fqbn="esp32:esp32:esp32c3", hardware_id="02:00:00:00:00:03")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(8).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["flash", "--yes", "--json"]).assert_json_ok()
    assert data["ok"] is True
    assert len(mocks.get_calls("arduino-cli")) >= 1


@e2e_test(id="T1-F06-02", tier=1, features=["F6"])
def test_f06_flash_succeeds_when_locked_serial_matches(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="UNO_MATCH_1")
    sandbox.write_duino_sdl(name="uno_ok", fqbn="arduino:avr:uno", hardware_id="uno_match_1")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["flash", "--yes", "--json"]).assert_json_ok()


@e2e_test(id="T1-F06-03", tier=1, features=["F6"])
def test_f06_flash_succeeds_when_board_moves_to_different_port(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", port="/dev/ttyACM2", serial="MOVED_SER_42")
    sandbox.write_duino_sdl(name="moved_ok", fqbn="arduino:avr:uno", hardware_id="moved_ser_42", port="/dev/ttyACM0")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["flash", "--yes", "--json"]).assert_json_ok()


@e2e_test(id="T1-F06-04", tier=1, features=["F6"])
def test_f06_status_reports_locked_and_target_match(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="MATCH_STATUS")
    sandbox.write_duino_sdl(name="st_ok", fqbn="arduino:avr:uno", hardware_id="match_status")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["locked"] is True
    assert data["connected"] is True
    assert data["target_match"] is True


@e2e_test(id="T1-F06-05", tier=1, features=["F6"])
def test_f06_unlocked_project_flashes_single_connected_board(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="ANY_BOARD_1")
    sandbox.write_duino_sdl(name="any_ok", fqbn="arduino:avr:uno", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["flash", "--yes", "--json"]).assert_json_ok()
