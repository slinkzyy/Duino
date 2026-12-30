"""Tier 3 Pairwise Integration Tests — 20 Cross-Feature Interaction Pairs (P01..P20)."""

from __future__ import annotations

import json
import time

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


@e2e_test(id="T3-P01", tier=3, features=["F4", "F5"])
def test_p01_lock_unlock_roundtrip_across_duino_json_and_inline(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32s3", mac="11:22:33:44:55:66", serial="112233445566")
    sandbox.write_duino_json({"name": "p01", "fqbn": "esp32:esp32:esp32s3", "hardware_id": "any", "source": "source/sketch.d"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lock", "--json"]).assert_json_ok()
    assert json.loads((sandbox.project_dir / "duino.json").read_text(encoding="utf-8"))["hardware_id"].lower() == "11:22:33:44:55:66"
    cli.run(["unlock", "--json"]).assert_json_ok()
    assert json.loads((sandbox.project_dir / "duino.json").read_text(encoding="utf-8"))["hardware_id"] == "any"


@e2e_test(id="T3-P02", tier=3, features=["F4", "F6"])
def test_p02_lock_then_swap_board_triggers_flash_interlock(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="BOARD_A")
    sandbox.write_duino_sdl(name="p02", fqbn="arduino:avr:uno", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lock", "--json"]).assert_json_ok()
    mocks.disconnect_all()
    mocks.add_board("uno", serial="BOARD_B")
    cli.run(["flash", "--yes", "--json"]).assert_failed().assert_json_error(stage="verify")


@e2e_test(id="T3-P03", tier=3, features=["F5", "F11"])
def test_p03_inline_config_with_ufcs_timing_and_i2c_scan_builds(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_inline_sketch(
        "import duino;\nvoid setup(){ serial(115200); i2c.begin.scan; }\nvoid loop(){ if (every(1.seconds)) pin(13).toggle; }\nmixin DuinoMain;\n",
        metadata={"name": "p03", "fqbn": "arduino:avr:uno", "hardware_id": "any"},
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T3-P04", tier=3, features=["F11", "F12"])
def test_p04_zero_boilerplate_sketch_with_full_ufcs_timing_ladder(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p04", fqbn="rp2040:rp2040:rpipico")
    sandbox.write_sketch(
        "import duino;\nauto led = pin(25);\n"
        "void setup(){ led.output; wait(10.us); }\n"
        "void loop(){ led.toggle; wait(500.ms); }\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T3-P05", tier=3, features=["F11", "F13"])
def test_p05_ufcs_rgb_and_pwm_compile_on_xtensa_and_riscv(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    for fqbn in ("esp32:esp32:esp32s3", "esp32:esp32:esp32c3"):
        sandbox.write_duino_sdl(name="p05", fqbn=fqbn)
        sandbox.write_sketch("import duino;\nvoid setup(){ pin(8).output.on; pwm(5, 5000, 8).percent(40); }\nvoid loop(){}\nmixin DuinoMain;\n")
        cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T3-P06", tier=3, features=["F13", "F14"])
def test_p06_curated_library_compiles_across_avr_xtensa_and_rp2040(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p06", fqbn="arduino:avr:uno")
    sandbox.write_sketch(
        "import duino;\nimport lib_servo;\nauto s = servo(9);\n"
        "void setup(){ s.angle(90); }\nvoid loop(){}\nmixin DuinoMain;\n"
    )
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    for fqbn in ("arduino:avr:uno", "esp32:esp32:esp32s3", "rp2040:rp2040:rpipico"):
        cli.run(["set-fqbn", fqbn, "--json"]).assert_json_ok()
        cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T3-P07", tier=3, features=["F15", "F16"])
def test_p07_mixed_registry_git_and_path_deps_listed_together(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    repo = mocks.create_bare_git_repo("P07GitLib", tag="v1.0.0")
    local = sandbox.create_local_c_lib("P07LocalLib", "P07LocalLib.h", "#pragma once\nint ok();\n")
    sandbox.write_duino_sdl(name="p07", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    cli.run(["lib", "add", "P07GitLib", "--git", str(repo), "--tag", "v1.0.0", "--json"]).assert_json_ok()
    cli.run(["lib", "add", "P07LocalLib", "--path", str(local), "--json"]).assert_json_ok()
    listed = cli.run(["lib", "list", "--json"]).assert_json_ok()["libraries"]
    assert len(listed) == 3


@e2e_test(id="T3-P08", tier=3, features=["F15", "F17"])
def test_p08_lib_add_followed_by_build_resolves_and_copies_bridge(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p08", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nimport lib_dht;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "dht", "--json"]).assert_json_ok()
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "lib_dht_bridge.cpp").is_file()


@e2e_test(id="T3-P09", tier=3, features=["F7", "F8"])
def test_p09_parsed_metrics_match_rendered_terminal_gauge(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=12902, flash_max=32256, ram_bytes=819, ram_max=2048)
    sandbox.write_duino_sdl(name="p09", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "40%" in res.stdout and "12,902" in res.stdout


@e2e_test(id="T3-P10", tier=3, features=["F7", "F9"])
def test_p10_build_json_resources_match_last_build_json_cache(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=7777, flash_max=32256, ram_bytes=444, ram_max=2048)
    sandbox.write_duino_sdl(name="p10", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    b = cli.run(["build", "--json"]).assert_json_ok()["resources"]
    i = cli.run(["info", "--json", "--quick"]).assert_json_ok()["resources"]
    assert b["flash_bytes"] == i["flash_bytes"] == 7777
    assert b["ram_bytes"] == i["ram_bytes"] == 444


@e2e_test(id="T3-P11", tier=3, features=["F7", "F10"])
def test_p11_build_metrics_available_when_gui_opens_project(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=10000, flash_max=32256, ram_bytes=500, ram_max=2048)
    sandbox.write_duino_sdl(name="p11", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T3-P12", tier=3, features=["F18", "F19"])
def test_p12_light_and_dark_themes_both_rehighlight_dlang_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p12", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){ pin(13).output; }\nvoid loop(){ wait(1.seconds); }\nmixin DuinoMain;\n")
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    for tid in ("duino-dark", "duino-light", "tokyo-night"):
        conf.write_text(f"[ui]\ntheme={tid}\n", encoding="utf-8")
        cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.8).assert_no_qml_errors()


@e2e_test(id="T3-P13", tier=3, features=["F18", "F20"])
def test_p13_imported_vscode_theme_persisted_in_qsettings_launches_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    tdir = sandbox.home_dir / ".config" / "Duino" / "themes"
    tdir.mkdir(parents=True, exist_ok=True)
    (tdir / "my-nord.json").write_text(
        '{"name": "My Nord", "type": "dark", "colors": {"editor.background": "#2e3440", "editor.foreground": "#eceff4"}}',
        encoding="utf-8",
    )
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=vscode-my-nord\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="p13")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T3-P14", tier=3, features=["F15", "F21"])
def test_p14_lib_search_marks_project_installed_libs_for_gui(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p14", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "ssd1306", "--json"]).assert_json_ok()
    res = cli.run(["lib", "search", "--category", "Display", "--json"]).assert_json_ok()["results"]
    oled = next(r for r in res if r["slug"] == "ssd1306")
    assert oled["installed"] is True


@e2e_test(id="T3-P15", tier=3, features=["F17", "F21"])
def test_p15_lib_remove_clears_installed_flag_in_gui_search_contract(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p15", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "ssd1306", "--json"]).assert_json_ok()
    cli.run(["lib", "remove", "ssd1306", "--json"]).assert_json_ok()
    res = cli.run(["lib", "search", "--category", "Display", "--json"]).assert_json_ok()["results"]
    oled = next(r for r in res if r["slug"] == "ssd1306")
    assert oled["installed"] is False


@e2e_test(id="T3-P16", tier=3, features=["F4", "F22"])
def test_p16_lock_reflected_immediately_in_duino_info_json(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="P16_LOCK")
    sandbox.write_duino_sdl(name="p16", fqbn="arduino:avr:uno", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    assert cli.run(["info", "--json", "--quick"]).assert_json_ok()["locked"] is False
    cli.run(["lock", "--json"]).assert_json_ok()
    assert cli.run(["info", "--json", "--quick"]).assert_json_ok()["locked"] is True


@e2e_test(id="T3-P17", tier=3, features=["F13", "F22"])
def test_p17_build_then_clean_then_rebuild_succeeds(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="p17", fqbn="esp32:esp32:esp32c3")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(8).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    cli.run(["clean", "--json"]).assert_json_ok()
    assert not (sandbox.project_dir / ".build").exists()
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "duino_app.S").is_file()


@e2e_test(id="T3-P18", tier=3, features=["F6", "F22"])
def test_p18_flash_followed_by_monitor_on_locked_pty_board(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    master_fd, slave_path = mocks.create_pty()
    mocks.add_board("uno", port="/dev/ttyACM0", serial="P18_SER", pty_slave=slave_path)
    sandbox.write_duino_sdl(name="p18", fqbn="arduino:avr:uno", hardware_id="p18_ser")
    sandbox.write_sketch("import duino;\nvoid setup(){serial(115200).println(\"boot\");}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["flash", "--yes", "--json"]).assert_json_ok()
    proc = cli.spawn_monitor(["--timestamp"])
    time.sleep(0.35)
    mocks.write_pty(master_fd, "boot ok\r\n")
    time.sleep(0.35)
    proc.terminate()
    out, _ = proc.communicate(timeout=3.0)
    assert "boot ok" in out


@e2e_test(id="T3-P19", tier=3, features=["F6", "F10"])
def test_p19_board_mismatch_reflected_in_status_and_gui_launch(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("esp32c3", mac="AA:BB:CC:DD:EE:01")
    sandbox.write_duino_sdl(name="p19", fqbn="esp32:esp32:esp32c3", hardware_id="ff:ff:ff:ff:ff:ff")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    st = cli.run(["status", "--json", "--quick"]).assert_ok().json()
    assert st["locked"] is True and st["target_match"] is False
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T3-P20", tier=3, features=["F14", "F17"])
def test_p20_non_curated_library_add_and_build_end_to_end(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_registry_lib("TinySensor", version="1.0.0", header_name="TinySensor.h",
                           header_code="#pragma once\nclass TinySensor { public: bool begin(){return true;} };\n")
    sandbox.write_duino_sdl(name="p20", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nimport lib_tinysensor;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "TinySensor", "--json"]).assert_json_ok()
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "lib_tinysensor_bridge.cpp").is_file()
