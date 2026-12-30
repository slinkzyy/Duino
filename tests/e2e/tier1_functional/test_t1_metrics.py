"""Tier 1 Functional Tests — F7..F10 Storage/RAM Metric Parser, Gauges, JSON & GUI Display (20 tests)."""

from __future__ import annotations

import json

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F7: Storage & RAM Metric Parser (5 tests) ---

@e2e_test(id="T1-F07-01", tier=1, features=["F7"])
def test_f07_parse_avr_flash_and_ram_bytes(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=3226, flash_max=32256, ram_bytes=205, ram_max=2048)
    sandbox.write_duino_sdl(name="m_avr", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["build", "--json"]).assert_json_ok()
    r = data["resources"]
    assert r["flash_bytes"] == 3226 and r["flash_max"] == 32256
    assert r["ram_bytes"] == 205 and r["ram_max"] == 2048


@e2e_test(id="T1-F07-02", tier=1, features=["F7"])
def test_f07_parse_esp32_flash_and_ram_bytes(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("esp32:esp32:esp32s3", flash_bytes=262144, flash_max=1310720, ram_bytes=16384, ram_max=327680)
    sandbox.write_duino_sdl(name="m_s3", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(48).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["build", "--json"]).assert_json_ok()
    r = data["resources"]
    assert r["flash_bytes"] == 262144 and r["flash_percent"] == 20
    assert r["ram_bytes"] == 16384 and r["ram_percent"] == 5


@e2e_test(id="T1-F07-03", tier=1, features=["F7"])
def test_f07_parse_rp2040_flash_and_ram_bytes(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("rp2040:rp2040:rpipico", flash_bytes=55232, flash_max=2093056, ram_bytes=12928, ram_max=262144)
    sandbox.write_duino_sdl(name="m_pico", fqbn="rp2040:rp2040:rpipico")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(25).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["build", "--json"]).assert_json_ok()
    r = data["resources"]
    assert r["flash_bytes"] == 55232 and r["ram_bytes"] == 12928


@e2e_test(id="T1-F07-04", tier=1, features=["F7"])
def test_f07_saves_last_build_json_artifact(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=1612, flash_max=32256, ram_bytes=102, ram_max=2048)
    sandbox.write_duino_sdl(name="m_persist", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    last_build = sandbox.project_dir / ".build" / "last_build.json"
    assert last_build.is_file()
    saved = json.loads(last_build.read_text(encoding="utf-8"))
    assert saved["resources"]["flash_bytes"] == 1612


@e2e_test(id="T1-F07-05", tier=1, features=["F7"])
def test_f07_info_reads_cached_last_build_metrics(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=4096, flash_max=32256, ram_bytes=512, ram_max=2048)
    sandbox.write_duino_sdl(name="m_info", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    info = cli.run(["info", "--json", "--quick"]).assert_json_ok()
    assert info["resources"]["flash_bytes"] == 4096
    assert info["resources"]["ram_bytes"] == 512


# --- F8: Visual CLI Memory Gauges (5 tests) ---

@e2e_test(id="T1-F08-01", tier=1, features=["F8"])
def test_f08_build_prints_firmware_memory_usage_banner(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=6451, flash_max=32256, ram_bytes=409, ram_max=2048)
    sandbox.write_duino_sdl(name="g_banner", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "FIRMWARE MEMORY USAGE" in res.stdout
    assert "Flash" in res.stdout and "RAM" in res.stdout


@e2e_test(id="T1-F08-02", tier=1, features=["F8"])
def test_f08_build_gauge_renders_ascii_progress_bar(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=16128, flash_max=32256, ram_bytes=1024, ram_max=2048)
    sandbox.write_duino_sdl(name="g_bar", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "#" in res.stdout and "50%" in res.stdout


@e2e_test(id="T1-F08-03", tier=1, features=["F8"])
def test_f08_build_gauge_formats_comma_separated_bytes(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=12345, flash_max=32256, ram_bytes=1024, ram_max=2048)
    sandbox.write_duino_sdl(name="g_comma", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "12,345" in res.stdout and "32,256" in res.stdout


@e2e_test(id="T1-F08-04", tier=1, features=["F8"])
def test_f08_flash_prints_memory_gauges(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="GAUGE_FLASH")
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=3226, flash_max=32256, ram_bytes=205, ram_max=2048)
    sandbox.write_duino_sdl(name="g_flash", fqbn="arduino:avr:uno", hardware_id="gauge_flash")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["flash", "--yes"]).assert_ok()
    assert "FIRMWARE MEMORY USAGE" in res.stdout


@e2e_test(id="T1-F08-05", tier=1, features=["F8"])
def test_f08_info_displays_last_build_gauges_in_terminal(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=6451, flash_max=32256, ram_bytes=409, ram_max=2048)
    sandbox.write_duino_sdl(name="g_info", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    res = cli.run(["info", "--quick"]).assert_ok()
    assert "Flash" in res.stdout and "RAM" in res.stdout


# --- F9: Structured JSON Memory Output (5 tests) ---

@e2e_test(id="T1-F09-01", tier=1, features=["F9"])
def test_f09_build_json_contains_all_resource_keys(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=1536, flash_max=32256, ram_bytes=128, ram_max=2048)
    sandbox.write_duino_sdl(name="j_keys", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["build", "--json"]).assert_json_ok()
    r = data["resources"]
    for k in ("flash_bytes", "flash_max", "flash_percent", "ram_bytes", "ram_max", "ram_percent"):
        assert k in r and isinstance(r[k], int), f"Missing or non-int key {k}"


@e2e_test(id="T1-F09-02", tier=1, features=["F9"])
def test_f09_build_json_stdout_is_pure_json_no_banner_bleed(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="j_pure", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_ok()
    assert res.stdout.lstrip().startswith("{")
    assert "FIRMWARE MEMORY USAGE" not in res.stdout


@e2e_test(id="T1-F09-03", tier=1, features=["F9"])
def test_f09_flash_json_includes_resources_object(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="JFLASH_1")
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=2048, flash_max=32256, ram_bytes=256, ram_max=2048)
    sandbox.write_duino_sdl(name="j_flash", fqbn="arduino:avr:uno", hardware_id="jflash_1")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["flash", "--yes", "--json"]).assert_json_ok()
    assert data["resources"]["flash_bytes"] == 2048
    assert data["resources"]["ram_bytes"] == 256


@e2e_test(id="T1-F09-04", tier=1, features=["F9"])
def test_f09_build_json_includes_partition_overflow_fields(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="j_part", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["build", "--json"]).assert_json_ok()
    assert data.get("partition_overflow", False) is False
    assert data["ok"] is True


@e2e_test(id="T1-F09-05", tier=1, features=["F9"])
def test_f09_build_json_percent_matches_ratio(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=8064, flash_max=32256, ram_bytes=512, ram_max=2048)
    sandbox.write_duino_sdl(name="j_ratio", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    r = cli.run(["build", "--json"]).assert_json_ok()["resources"]
    assert r["flash_percent"] == 25
    assert r["ram_percent"] == 25


# --- F10: GUI Resource Display & Safety Badge (5 tests) ---

@e2e_test(id="T1-F10-01", tier=1, features=["F10"])
def test_f10_gui_launches_with_locked_project_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="GUI_LOCK_1")
    sandbox.write_duino_sdl(name="gui_lock", fqbn="arduino:avr:uno", hardware_id="gui_lock_1")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=1.0)
    res.assert_no_qml_errors()


@e2e_test(id="T1-F10-02", tier=1, features=["F10"])
def test_f10_gui_launches_with_cached_resource_metrics(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=9676, flash_max=32256, ram_bytes=614, ram_max=2048)
    sandbox.write_duino_sdl(name="gui_res", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    res = cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=1.0)
    res.assert_no_qml_errors()


@e2e_test(id="T1-F10-03", tier=1, features=["F10"])
def test_f10_qml_exposes_safety_badge_and_mem_color_helpers(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "id: safetyBadge" in qml
    assert "function memColor(" in qml
    assert "function safetyColor(" in qml


@e2e_test(id="T1-F10-04", tier=1, features=["F10"])
def test_f10_backend_exposes_flash_ram_and_lock_properties(sandbox: DuinoSandbox) -> None:
    hdr = sandbox.read_repo_file("gui/src/backend.h")
    for prop in ("flashPercent", "ramPercent", "locked", "boardMismatch", "hardwareId"):
        assert prop in hdr, f"Missing Q_PROPERTY {prop} in backend.h"


@e2e_test(id="T1-F10-05", tier=1, features=["F10"])
def test_f10_status_json_provides_all_gui_badge_fields(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32s3", mac="02:00:00:00:00:02")
    sandbox.write_duino_sdl(name="gui_st", fqbn="esp32:esp32:esp32s3", hardware_id="02:00:00:00:00:02")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    st = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    for k in ("loaded", "connected", "locked", "target_match", "hardware_id", "fqbn"):
        assert k in st
