"""Tier 2 Boundary & Error Injection Tests — F4..F6 Locking, Config & Safety Interlock Boundaries (15 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F4 Boundaries (5 tests) ---

@e2e_test(id="T2-F04-01", tier=2, features=["F4"])
def test_t2_f04_lock_fails_when_no_boards_connected(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="lk_none", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "--json"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F04-02", tier=2, features=["F4"])
def test_t2_f04_lock_fails_when_ambiguous_multiple_boards_no_selector(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", port="/dev/ttyACM0", serial="A1")
    mocks.add_board("esp32s3", port="/dev/ttyACM1", mac="AA:BB:CC:DD:EE:02")
    sandbox.write_duino_sdl(name="lk_ambig", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "--json"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F04-03", tier=2, features=["F4"])
def test_t2_f04_lock_fails_for_unknown_selector(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", port="/dev/ttyACM0", serial="REAL1")
    sandbox.write_duino_sdl(name="lk_bad", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lock", "DE:AD:BE:EF:00:00", "--json"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F04-04", tier=2, features=["F4"])
def test_t2_f04_lock_without_project_fails_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="NO_PROJ")
    res = cli.run(["lock", "--json"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F04-05", tier=2, features=["F4"])
def test_t2_f04_unlock_without_project_fails_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    res = cli.run(["unlock", "--json"]).assert_failed()
    res.assert_json_error()


# --- F5 Boundaries (5 tests) ---

@e2e_test(id="T2-F05-01", tier=2, features=["F5"])
def test_t2_f05_corrupted_duino_json_handled_without_crash(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    (sandbox.project_dir / "duino.json").write_text("{ invalid json !!!", encoding="utf-8")
    res = cli.run(["status", "--json", "--quick"])
    assert res.returncode in (0, 1)


@e2e_test(id="T2-F05-02", tier=2, features=["F5"])
def test_t2_f05_inline_header_ignores_duino_tag_inside_string_literal(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_sketch(
        'import duino;\nvoid setup(){ serial(115200).println("@duino: hardware_id=\\"FAKE\\""); }\n'
        'void loop(){}\nmixin DuinoMain;\n'
    )
    data = cli.run(["status", "--json", "--quick"]).json()
    assert data.get("hardware_id", "") != "FAKE"


@e2e_test(id="T2-F05-03", tier=2, features=["F5"])
def test_t2_f05_duino_sdl_takes_precedence_over_duino_json(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="from_sdl", fqbn="arduino:avr:uno")
    sandbox.write_duino_json({"name": "from_json", "fqbn": "esp32:esp32:esp32", "source": "source/sketch.d"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["project"]["name"] == "from_sdl"


@e2e_test(id="T2-F05-04", tier=2, features=["F5"])
def test_t2_f05_utf8_project_name_and_comments_roundtrip(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="UTF8_SER")
    sandbox.write_duino_sdl(name="café-bot", fqbn="arduino:avr:uno", hardware_id="any")
    sandbox.write_sketch("// café ⚡ sensor\nimport duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lock", "--json"]).assert_json_ok()
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["project"]["name"] == "café-bot"


@e2e_test(id="T2-F05-05", tier=2, features=["F5"])
def test_t2_f05_empty_duino_sdl_does_not_crash_status(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    (sandbox.project_dir / "duino.sdl").write_text("", encoding="utf-8")
    res = cli.run(["status", "--json", "--quick"])
    assert res.returncode == 0


# --- F6 Boundaries (5 tests) ---

@e2e_test(id="T2-F06-01", tier=2, features=["F6"])
def test_t2_f06_flash_aborts_on_mac_mismatch_and_never_invokes_upload(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32s3", mac="AA:AA:AA:AA:AA:AA")
    sandbox.write_duino_sdl(name="mm_mac", fqbn="esp32:esp32:esp32s3", hardware_id="bb:bb:bb:bb:bb:bb")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes", "--json"]).assert_failed()
    data = res.assert_json_error(stage="verify")
    assert data["expected_hardware_id"].lower() == "bb:bb:bb:bb:bb:bb"
    assert not any("upload" in c["argv"] for c in mocks.get_calls("arduino-cli"))


@e2e_test(id="T2-F06-02", tier=2, features=["F6"])
def test_t2_f06_flash_aborts_when_zero_boards_connected(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="mm_none", fqbn="arduino:avr:uno", hardware_id="uno_123")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes", "--json"]).assert_failed()
    res.assert_json_error(stage="detect")


@e2e_test(id="T2-F06-03", tier=2, features=["F6"])
def test_t2_f06_flash_aborts_on_serial_mismatch_between_two_boards(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", port="/dev/ttyACM0", serial="WRONG_1")
    mocks.add_board("uno", port="/dev/ttyACM1", serial="WRONG_2")
    sandbox.write_duino_sdl(name="mm_two", fqbn="arduino:avr:uno", hardware_id="expected_3")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes", "--json"]).assert_failed()
    res.assert_json_error(stage="verify")


@e2e_test(id="T2-F06-04", tier=2, features=["F6"])
def test_t2_f06_status_flags_target_match_false_when_wrong_board_plugged(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="OTHER_BOARD")
    sandbox.write_duino_sdl(name="st_mm", fqbn="arduino:avr:uno", hardware_id="my_board")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert data["locked"] is True
    assert data["target_match"] is False


@e2e_test(id="T2-F06-05", tier=2, features=["F6"])
def test_t2_f06_flash_text_mode_prints_mismatch_banner_and_bootsel_hint(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="mm_txt", fqbn="arduino:avr:uno", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes"]).assert_failed()
    assert "BOOTSEL" in res.stdout
