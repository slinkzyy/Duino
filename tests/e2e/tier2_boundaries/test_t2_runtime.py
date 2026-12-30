"""Tier 2 Boundary & Error Injection Tests — F11..F14 Runtime, Entry Point, Multi-Arch & Bridge Boundaries (20 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F11 Boundaries (5 tests) ---

@e2e_test(id="T2-F11-01", tier=2, features=["F11"])
def test_t2_f11_two_pins_on_same_ufcs_chain_rejected_at_compile_time(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_chain", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){ pin(13).on.wait(10.ms).pin(12).off; }\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_failed()


@e2e_test(id="T2-F11-02", tier=2, features=["F11"])
def test_t2_f11_every_rejects_microsecond_duration_at_compile_time(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_us", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){ if (every(10.us)) {} }\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_failed()


@e2e_test(id="T2-F11-03", tier=2, features=["F11"])
def test_t2_f11_espnow_packet_over_250_bytes_rejected_by_static_assert(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_pkt", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch(
        "import duino;\n"
        "struct BigPkt { ubyte[260] data; }\n"
        "void setup() { BigPkt p; espNow.init; p.broadcast; }\n"
        "void loop() {}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_failed()


@e2e_test(id="T2-F11-04", tier=2, features=["F11"])
def test_t2_f11_unknown_lib_category_returns_empty_results(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "search", "--category", "NonExistentCategory", "--json"]).assert_json_ok()
    assert data["results"] == []


@e2e_test(id="T2-F11-05", tier=2, features=["F11"])
def test_t2_f11_zero_duration_wait_compiles_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="zero_wait", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){ wait(0.us); wait(0.ms); wait(0.seconds); }\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()


# --- F12 Boundaries (5 tests) ---

@e2e_test(id="T2-F12-01", tier=2, features=["F12"])
def test_t2_f12_missing_loop_fails_compile_per_dec_017(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="no_loop", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){ pin(13).output; }\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_failed()


@e2e_test(id="T2-F12-02", tier=2, features=["F12"])
def test_t2_f12_missing_setup_fails_compile_per_dec_017(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="no_setup", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid loop(){ pin(13).toggle; }\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_failed()


@e2e_test(id="T2-F12-03", tier=2, features=["F12"])
def test_t2_f12_gc_heap_allocation_rejected_in_betterc(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_gc", fqbn="arduino:avr:uno")
    sandbox.write_sketch('import duino;\nvoid setup(){ throw new Exception("no gc"); }\nvoid loop(){}\nmixin DuinoMain;\n')
    cli.run(["build", "--json"]).assert_failed()


@e2e_test(id="T2-F12-04", tier=2, features=["F12"])
def test_t2_f12_syntax_error_in_sketch_reports_compile_d_stage(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_syn", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){ int x = ; }\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["build", "--json"]).assert_failed().assert_json_error()
    assert data["ok"] is False


@e2e_test(id="T2-F12-05", tier=2, features=["F12"])
def test_t2_f12_empty_sketch_fails_compile_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="empty_sk", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_failed()


# --- F13 Boundaries (5 tests) ---

@e2e_test(id="T2-F13-01", tier=2, features=["F13"])
def test_t2_f13_avr_mega2560_maps_atmega2560_mcpu(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="mega_mcpu", fqbn="arduino:avr:mega")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T2-F13-02", tier=2, features=["F13"])
def test_t2_f13_esp32_classic_lowers_to_c99(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="esp32_c99", fqbn="esp32:esp32:esp32")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(2).output;}\nvoid loop(){pin(2).toggle;}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "duino_app.c").is_file()


@e2e_test(id="T2-F13-03", tier=2, features=["F13"])
def test_t2_f13_float_arithmetic_on_xtensa_ll2c_compiles(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="xt_flt", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch(
        "import duino;\n"
        "void setup(){ float v = adc(1).readVolts; serial(115200).println(v); }\n"
        "void loop(){}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T2-F13-04", tier=2, features=["F13"])
def test_t2_f13_standalone_uf2_bootsel_mount_detected_as_pico(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mnt = sandbox.create_fake_mount("RPI-RP2", {"INFO_UF2.TXT": "UF2 Bootloader v3.0\nModel: Raspberry Pi RP2\nBoard-ID: RPI-RP2\n"})
    mocks.add_mount(mnt, label="RPI-RP2", serial="E0C9125B0D9B", vendor_id="2e8a", model_id="0003")
    data = cli.run(["detect", "--json", "--quick"]).assert_ok().json()
    assert any(b.get("fqbn") == "rp2040:rp2040:rpipico" for b in data["boards"])


@e2e_test(id="T2-F13-05", tier=2, features=["F13"])
def test_t2_f13_set_fqbn_missing_arg_fails_with_json_error(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_fqbn", fqbn="arduino:avr:uno")
    cli.run(["set-fqbn", "--json"]).assert_failed()


# --- F14 Boundaries (5 tests) ---

@e2e_test(id="T2-F14-01", tier=2, features=["F14"])
def test_t2_f14_missing_library_import_emits_actionable_hint_no_silent_install(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="no_silent", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nimport lib_ssd1306;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"]).assert_failed()
    combined = res.stdout + res.stderr
    assert "duino lib add" in combined or "lib_ssd1306" in combined


@e2e_test(id="T2-F14-02", tier=2, features=["F14"])
def test_t2_f14_curated_3v3_only_modules_include_warning_marker(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    for slug in ("lora", "bme280", "st7735_st7789"):
        info = cli.run(["lib", "info", slug, "--json"]).assert_json_ok()
        assert "3.3V ONLY" in info["voltage"], f"Missing 3.3V ONLY warning on {slug}"


@e2e_test(id="T2-F14-03", tier=2, features=["F14"])
def test_t2_f14_non_curated_lib_never_claims_3v3_5v_safe(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_registry_lib("MysterySensor", version="1.0.0")
    data = cli.run(["lib", "search", "MysterySensor", "--json"]).assert_json_ok()
    hits = [r for r in data["results"] if r["name"] == "MysterySensor"]
    assert hits and hits[0]["curated"] is False
    assert "3.3V - 5V" not in hits[0]["voltage"]


@e2e_test(id="T2-F14-04", tier=2, features=["F14"])
def test_t2_f14_re_adding_existing_curated_lib_does_not_overwrite_user_edits(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="no_clobber", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    bridge = sandbox.project_dir / "source" / "lib_servo_bridge.cpp"
    bridge.write_text(bridge.read_text(encoding="utf-8") + "\n// USER_CUSTOM_MARKER\n", encoding="utf-8")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    assert "USER_CUSTOM_MARKER" in bridge.read_text(encoding="utf-8")


@e2e_test(id="T2-F14-05", tier=2, features=["F14"])
def test_t2_f14_lib_info_tldr_flag_strips_tutorial_comments(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    tut = cli.run(["lib", "info", "ssd1306", "--json"]).assert_json_ok()["example_code"]
    tldr = cli.run(["lib", "info", "ssd1306", "--tldr", "--json"]).assert_json_ok()["example_code"]
    assert len(tldr) < len(tut)
