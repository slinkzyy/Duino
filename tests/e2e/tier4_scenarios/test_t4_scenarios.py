"""Tier 4 Real-World End-User Application Scenarios (S1..S6)."""

from __future__ import annotations

import json
import time

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


@e2e_test(id="T4-S01", tier=4, features=["F3", "F5", "F11", "F12", "F13"])
def test_s01_newcomer_zero_boilerplate_blink_onboarding(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    """Scenario 1: Newcomer runs `duino init`, writes zero-boilerplate blink, builds & flashes."""
    mocks.add_board("rpipico", port="/dev/ttyACM0", serial="PICO_ONBOARD_1")
    proj = sandbox.root / "my_first_pico"
    cli.run(["init", str(proj), "--port", "/dev/ttyACM0", "--json"]).assert_json_ok()
    sandbox.write_sketch(
        "import duino;\n"
        "auto led = pin(25);\n"
        "void setup() { led.output; serial(115200).println(\"Hello Pico!\"); }\n"
        "void loop() { led.toggle; wait(1.seconds); }\n"
        "mixin DuinoMain;\n",
        target_dir=proj,
    )
    cli.run(["build", "--json"], cwd=proj).assert_json_ok()
    cli.run(["flash", "--yes", "--json"], cwd=proj).assert_json_ok()


@e2e_test(id="T4-S02", tier=4, features=["F4", "F5", "F6", "F9"])
def test_s02_multi_board_production_locking_and_interlock(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    """Scenario 2: Two boards plugged in; lock to ESP32-S3 MAC; swap to UNO -> abort; restore -> flash."""
    mocks.add_board("uno", port="/dev/ttyACM0", serial="PROD_UNO")
    mocks.add_board("esp32s3", port="/dev/ttyACM1", mac="02:00:00:00:00:02")
    sandbox.write_duino_sdl(name="prod_s3", fqbn="esp32:esp32:esp32s3", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(48).red;}\nvoid loop(){}\nmixin DuinoMain;\n")

    cli.run(["lock", "/dev/ttyACM1", "--json"]).assert_json_ok()
    mocks.disconnect_board("/dev/ttyACM1")
    cli.run(["flash", "--yes", "--json"]).assert_failed().assert_json_error(stage="verify")

    mocks.add_board("esp32s3", port="/dev/ttyACM2", mac="02:00:00:00:00:02")
    res = cli.run(["flash", "--yes", "--json"]).assert_json_ok()
    assert res["resources"]["flash_bytes"] > 0


@e2e_test(id="T4-S03", tier=4, features=["F13", "F14", "F15", "F16", "F17"])
def test_s03_library_lifecycle_and_cross_target_bridging(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    """Scenario 3: Search, inspect, add curated + git + path libs, build on ESP32-S3, remove cleanly."""
    repo = mocks.create_bare_git_repo("TelemetryGit", tag="v1.0.0")
    local = sandbox.create_local_c_lib("FilterLocal", "FilterLocal.h", "#pragma once\nint filt(int x){return x;}\n")
    sandbox.write_duino_sdl(name="lib_life", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch(
        "import duino;\nimport lib_buzzer;\nauto spk = buzzer(4);\n"
        "void setup(){ spk.playPokemonTheme; }\nvoid loop(){}\nmixin DuinoMain;\n"
    )

    cli.run(["lib", "search", "--category", "Physical Output", "--json"]).assert_json_ok()
    cli.run(["lib", "info", "buzzer", "--tldr", "--json"]).assert_json_ok()
    cli.run(["lib", "add", "buzzer", "--json"]).assert_json_ok()
    cli.run(["lib", "add", "TelemetryGit", "--git", str(repo), "--tag", "v1.0.0", "--json"]).assert_json_ok()
    cli.run(["lib", "add", "FilterLocal", "--path", str(local), "--json"]).assert_json_ok()

    cli.run(["build", "--json"]).assert_json_ok()
    cli.run(["lib", "remove", "FilterLocal", "--json"]).assert_json_ok()
    remaining = cli.run(["lib", "list", "--json"]).assert_json_ok()["libraries"]
    assert len(remaining) == 2


@e2e_test(id="T4-S04", tier=4, features=["F10", "F18", "F19", "F20", "F21"])
def test_s04_gui_theme_switching_and_persistence_session(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    """Scenario 4: Configure Omarchy Live + custom Zed theme + installed libs, launch GUI cleanly."""
    sandbox.omarchy_theme_dir.mkdir(parents=True, exist_ok=True)
    (sandbox.omarchy_theme_dir / "colors.toml").write_text(
        'mode = "dark"\naccent = "#00b4b8"\nbackground = "#111419"\nforeground = "#e6edf3"\n',
        encoding="utf-8",
    )
    tdir = sandbox.home_dir / ".config" / "Duino" / "themes"
    tdir.mkdir(parents=True, exist_ok=True)
    (tdir / "workbench-zed.json").write_text(json.dumps({
        "themes": [{
            "name": "Workbench Dark",
            "appearance": "dark",
            "style": {"editor.background": "#12151c", "text": "#e6edf3", "syntax": {"keyword": {"color": "#e0524a"}}},
        }],
    }), encoding="utf-8")
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=duino-dark\n", encoding="utf-8")

    mocks.add_board("esp32s3", mac="02:00:00:00:00:02")
    sandbox.write_duino_sdl(name="gui_full", fqbn="esp32:esp32:esp32s3", hardware_id="02:00:00:00:00:02")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(48).cyan;}\nvoid loop(){wait(1.seconds);}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "ssd1306", "--json"]).assert_json_ok()
    cli.run(["build", "--json"]).assert_json_ok()
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=1.0).assert_no_qml_errors()


@e2e_test(id="T4-S05", tier=4, features=["F1", "F2", "F3", "F7", "F8", "F9", "F22"])
def test_s05_full_project_diagnostics_clean_and_memory_gauges(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    """Scenario 5: Run doctor, build with gauges, inspect info, clean .build, rebuild."""
    mocks.add_board("uno", serial="DIAG_UNO_1")
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=4838, flash_max=32256, ram_bytes=307, ram_max=2048)
    sandbox.write_duino_sdl(name="diag_proj", fqbn="arduino:avr:uno", hardware_id="diag_uno_1")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){pin(13).toggle;}\nmixin DuinoMain;\n")

    doc = cli.run(["doctor", "--json"]).json()
    assert len(doc["checks"]) >= 3

    build_txt = cli.run(["build"]).assert_ok().stdout
    assert "FIRMWARE MEMORY USAGE" in build_txt and "15%" in build_txt

    info = cli.run(["info", "--json", "--quick"]).assert_json_ok()
    assert info["resources"]["flash_bytes"] == 4838

    cli.run(["clean", "--json"]).assert_json_ok()
    assert not (sandbox.project_dir / ".build").exists()
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T4-S06", tier=4, features=["F6", "F10", "F22"])
def test_s06_hardware_disconnect_mid_session_and_reconnection_safety(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    """Scenario 6: Connected locked board streams serial, disconnects mid-session, then reconnects on new port."""
    master_fd, slave_path = mocks.create_pty()
    mocks.add_board("uno", port="/dev/ttyACM0", serial="RECONN_SER_7", pty_slave=slave_path)
    sandbox.write_duino_sdl(name="reconn_proj", fqbn="arduino:avr:uno", hardware_id="reconn_ser_7")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")

    assert cli.run(["status", "--json", "--quick"]).assert_ok().json()["connected"] is True

    # Disconnect mid-session -> status & flash safely report disconnected
    mocks.disconnect_all()
    assert cli.run(["status", "--json", "--quick"]).assert_ok().json()["connected"] is False
    cli.run(["flash", "--yes", "--json"]).assert_failed().assert_json_error(stage="detect")

    # Reconnect on /dev/ttyACM2 -> monitor streams cleanly
    mocks.add_board("uno", port="/dev/ttyACM2", serial="RECONN_SER_7", pty_slave=slave_path)
    assert cli.run(["status", "--json", "--quick"]).assert_ok().json()["connected"] is True
    proc = cli.spawn_monitor(["--timestamp"])
    time.sleep(0.35)
    mocks.write_pty(master_fd, "reconnected!\r\n")
    time.sleep(0.35)
    proc.terminate()
    out, _ = proc.communicate(timeout=3.0)
    assert "reconnected!" in out
