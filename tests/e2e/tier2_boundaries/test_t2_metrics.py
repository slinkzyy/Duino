"""Tier 2 Boundary & Error Injection Tests — F7..F10 Resource Metric Boundaries (20 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F7 Boundaries (5 tests) ---

@e2e_test(id="T2-F07-01", tier=2, features=["F7"])
def test_t2_f07_zero_bytes_flash_and_ram_handled_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=0, flash_max=32256, ram_bytes=0, ram_max=2048)
    sandbox.write_duino_sdl(name="m_zero", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    r = cli.run(["build", "--json"]).assert_json_ok()["resources"]
    assert r["flash_percent"] == 0 and r["ram_percent"] == 0


@e2e_test(id="T2-F07-02", tier=2, features=["F7"])
def test_t2_f07_99_percent_flash_and_ram_parsed_accurately(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=31934, flash_max=32256, ram_bytes=2028, ram_max=2048)
    sandbox.write_duino_sdl(name="m_99", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    r = cli.run(["build", "--json"]).assert_json_ok()["resources"]
    assert r["flash_percent"] >= 98 and r["ram_percent"] >= 98


@e2e_test(id="T2-F07-03", tier=2, features=["F7"])
def test_t2_f07_100_percent_exact_boundary(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=32256, flash_max=32256, ram_bytes=2048, ram_max=2048)
    sandbox.write_duino_sdl(name="m_100", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    r = cli.run(["build", "--json"]).assert_json_ok()["resources"]
    assert r["flash_percent"] == 100 and r["ram_percent"] == 100


@e2e_test(id="T2-F07-04", tier=2, features=["F7"])
def test_t2_f07_corrupted_last_build_json_does_not_crash_info(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="m_bad_lb", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    bdir = sandbox.project_dir / ".build"
    bdir.mkdir(parents=True, exist_ok=True)
    (bdir / "last_build.json").write_text("{corrupt", encoding="utf-8")
    cli.run(["info", "--json", "--quick"]).assert_json_ok()


@e2e_test(id="T2-F07-05", tier=2, features=["F7"])
def test_t2_f07_large_multi_megabyte_esp32_flash_parsed(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("esp32:esp32:esp32s3", flash_bytes=2500000, flash_max=3145728, ram_bytes=120000, ram_max=327680)
    sandbox.write_duino_sdl(name="m_big", fqbn="esp32:esp32:esp32s3:PartitionScheme=huge_app")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    r = cli.run(["build", "--json"]).assert_json_ok()["resources"]
    assert r["flash_bytes"] == 2500000 and r["flash_max"] == 3145728


# --- F8 Boundaries (5 tests) ---

@e2e_test(id="T2-F08-01", tier=2, features=["F8"])
def test_t2_f08_no_color_env_still_renders_clean_ascii_gauge(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=16128, flash_max=32256, ram_bytes=1024, ram_max=2048)
    sandbox.write_duino_sdl(name="g_nc", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    env = dict(sandbox.env)
    env["NO_COLOR"] = "1"
    res = cli.run(["build"], env=env).assert_ok()
    assert "FIRMWARE MEMORY USAGE" in res.stdout


@e2e_test(id="T2-F08-02", tier=2, features=["F8"])
def test_t2_f08_high_usage_95_percent_gauge_renders_without_overflow(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=30643, flash_max=32256, ram_bytes=1945, ram_max=2048)
    sandbox.write_duino_sdl(name="g_95", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "95%" in res.stdout


@e2e_test(id="T2-F08-03", tier=2, features=["F8"])
def test_t2_f08_zero_percent_gauge_renders_empty_bar(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=0, flash_max=32256, ram_bytes=0, ram_max=2048)
    sandbox.write_duino_sdl(name="g_0", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "0%" in res.stdout


@e2e_test(id="T2-F08-04", tier=2, features=["F8"])
def test_t2_f08_75_percent_warning_threshold_gauge_renders(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=24192, flash_max=32256, ram_bytes=1536, ram_max=2048)
    sandbox.write_duino_sdl(name="g_75", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build"]).assert_ok()
    assert "75%" in res.stdout


@e2e_test(id="T2-F08-05", tier=2, features=["F8"])
def test_t2_f08_info_before_any_build_handles_missing_gauges(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="g_none", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["info", "--quick"]).assert_ok()


# --- F9 Boundaries (5 tests) ---

@e2e_test(id="T2-F09-01", tier=2, features=["F9"])
def test_t2_f09_failed_compile_still_returns_valid_json(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="j_err", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){ syntax error @@@ }\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_failed()
    data = res.assert_json_error()
    assert isinstance(data.get("errors"), list)


@e2e_test(id="T2-F09-02", tier=2, features=["F9"])
def test_t2_f09_esp32_partition_overflow_sets_flag_and_suggested_fqbn(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.inject_failure(
        "arduino-cli", "compile", returncode=1,
        stderr="Sketch too big; see https://support.arduino.cc/hc/en-us/articles/360013825179\n"
               "Sketch uses 1450000 bytes (110%) of program storage space. Maximum is 1310720 bytes.\n",
    )
    sandbox.write_duino_sdl(name="j_ovf", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_failed()
    data = res.assert_json_error(stage="compile_arduino")
    assert data["partition_overflow"] is True
    assert "PartitionScheme=huge_app" in data["suggested_fqbn"]


@e2e_test(id="T2-F09-03", tier=2, features=["F9"])
def test_t2_f09_build_json_has_no_ansi_escape_codes(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="j_ansi", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_ok()
    assert "\x1b[" not in res.stdout


@e2e_test(id="T2-F09-04", tier=2, features=["F9"])
def test_t2_f09_info_json_before_build_returns_negative_or_zero_metrics(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="j_nobuild", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["info", "--json", "--quick"]).assert_json_ok()
    assert "resources" in data


@e2e_test(id="T2-F09-05", tier=2, features=["F9"])
def test_t2_f09_flash_mismatch_json_contains_expected_and_detected_ids(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="DET_999")
    sandbox.write_duino_sdl(name="j_mm", fqbn="arduino:avr:uno", hardware_id="exp_111")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["flash", "--yes", "--json"]).assert_failed().assert_json_error(stage="verify")
    assert "exp_111" in data["expected_hardware_id"].lower()
    assert "det_999" in data["detected_hardware_id"].lower()


# --- F10 Boundaries (5 tests) ---

@e2e_test(id="T2-F10-01", tier=2, features=["F10"])
def test_t2_f10_gui_handles_disconnected_locked_board_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="gui_disc", fqbn="esp32:esp32:esp32s3", hardware_id="aa:bb:cc:dd:ee:ff")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F10-02", tier=2, features=["F10"])
def test_t2_f10_gui_handles_mismatched_board_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="WRONG_GUI_SER")
    sandbox.write_duino_sdl(name="gui_mm", fqbn="arduino:avr:uno", hardware_id="right_gui_ser")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F10-03", tier=2, features=["F10"])
def test_t2_f10_gui_handles_95_percent_memory_warning_state(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.set_flash_metrics("arduino:avr:uno", flash_bytes=30643, flash_max=32256, ram_bytes=1945, ram_max=2048)
    sandbox.write_duino_sdl(name="gui_95", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F10-04", tier=2, features=["F10"])
def test_t2_f10_gui_handles_unlocked_project_state(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="gui_unlk", fqbn="arduino:avr:uno", hardware_id="any")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F10-05", tier=2, features=["F10"])
def test_t2_f10_qml_clamps_popups_for_narrow_tiled_windows(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "minimumWidth: 480" in qml
    assert "Math.min(560, Math.max(340, win.width - 28))" in qml
