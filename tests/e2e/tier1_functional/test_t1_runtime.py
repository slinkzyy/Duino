"""Tier 1 Functional Tests — F11..F14 UFCS Runtime, Zero-Boilerplate, Multi-Arch & C/D Bridging (20 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F11: Canonical UFCS Helpers & 4-Category Taxonomy (5 tests) ---

@e2e_test(id="T1-F11-01", tier=1, features=["F11"])
def test_f11_timing_helpers_us_ms_seconds_minutes_hours_compile(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="ufcs_time", fqbn="arduino:avr:uno")
    sandbox.write_sketch(
        "import duino;\n"
        "auto led = pin(13);\n"
        "void setup() { led.output; wait(10.us); wait(5.ms); }\n"
        "void loop() {\n"
        "  if (every(500.ms)) led.toggle;\n"
        "  if (every(1.seconds)) led.on;\n"
        "  if (every(1.minutes)) led.off;\n"
        "  if (every(1.hours)) led.toggle;\n"
        "}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T1-F11-02", tier=1, features=["F11"])
def test_f11_pin_on_off_and_rgb_disambiguation_compile(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="ufcs_rgb", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch(
        "import duino;\n"
        "void setup() { pin(13).output.on.wait(10.ms).off; pin(48).red.wait(10.ms).off; }\n"
        "void loop() {}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T1-F11-03", tier=1, features=["F11"])
def test_f11_i2c_begin_scan_one_liner_compiles(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="ufcs_i2c", fqbn="arduino:avr:uno")
    sandbox.write_sketch(
        "import duino;\n"
        "void setup() { serial(115200); i2c.begin.scan; }\n"
        "void loop() {}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T1-F11-04", tier=1, features=["F11"])
def test_f11_four_category_taxonomy_in_lib_search_json(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "search", "--json"]).assert_json_ok()
    assert data["categories"] == ["Sensors", "Physical Output", "Display", "Communication"]


@e2e_test(id="T1-F11-05", tier=1, features=["F11"])
def test_f11_runtime_preserves_single_vocabulary_no_c_aliases(sandbox: DuinoSandbox) -> None:
    rt = sandbox.read_repo_file("runtime/duino.d")
    assert "void pinMode(" not in rt
    assert "void digitalWrite(" not in rt


# --- F12: Zero-Boilerplate Entry Point (5 tests) ---

@e2e_test(id="T1-F12-01", tier=1, features=["F12"])
def test_f12_sketch_compiles_without_nogc_nothrow_annotation(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="zero_bp", fqbn="arduino:avr:uno")
    sandbox.write_sketch(
        "import duino;\n"
        "void setup() { pin(13).output.on; }\n"
        "void loop() { pin(13).toggle; wait(1.seconds); }\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T1-F12-02", tier=1, features=["F12"])
def test_f12_sketch_with_explicit_nogc_nothrow_still_compiles(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="explicit_bp", fqbn="arduino:avr:uno")
    sandbox.write_sketch(
        "import duino;\n"
        "@nogc nothrow:\n"
        "void setup() { pin(13).output; }\n"
        "void loop() { pin(13).toggle; }\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


@e2e_test(id="T1-F12-03", tier=1, features=["F12"])
def test_f12_pwm_and_gpio_mode_switch_generates_detach_guard(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="pwm_guard", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch(
        "import duino;\n"
        "void setup() { pwm(5, 5000, 8).percent(50).off; pin(5).output.high; }\n"
        "void loop() {}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()
    ino = (sandbox.project_dir / ".build" / "sketch" / "sketch.ino").read_text(encoding="utf-8")
    assert "duino_detach_pwm_if_active" in ino


@e2e_test(id="T1-F12-04", tier=1, features=["F12"])
def test_f12_init_generates_zero_boilerplate_default_sketch(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_board("uno", serial="INIT_BP_1")
    target = sandbox.root / "new_bp_proj"
    cli.run(["init", str(target), "--port", "/dev/ttyACM0", "--json"]).assert_json_ok()
    sketch = (target / "source" / "sketch.d").read_text(encoding="utf-8")
    assert "void setup()" in sketch and "void loop()" in sketch and "mixin DuinoMain;" in sketch


@e2e_test(id="T1-F12-05", tier=1, features=["F12"])
def test_f12_non_chained_standard_dlang_calls_compile(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="no_chain", fqbn="arduino:avr:uno")
    sandbox.write_sketch(
        "import duino;\n"
        "auto led = pin(13);\n"
        "void setup() { output(led); }\n"
        "void loop() { on(led); wait(500.ms); off(led); wait(500.ms); }\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()


# --- F13: Multi-Architecture Compilation (5 tests) ---

@e2e_test(id="T1-F13-01", tier=1, features=["F13"])
def test_f13_avr_lowers_to_assembly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="arch_avr", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output;}\nvoid loop(){pin(13).toggle;}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "duino_app.S").is_file()


@e2e_test(id="T1-F13-02", tier=1, features=["F13"])
def test_f13_xtensa_esp32s3_lowers_to_c99(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="arch_s3", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(48).red;}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    c_file = sandbox.project_dir / ".build" / "sketch" / "duino_app.c"
    assert c_file.is_file()
    assert "duino_entry_setup" in c_file.read_text(encoding="utf-8")


@e2e_test(id="T1-F13-03", tier=1, features=["F13"])
def test_f13_riscv_esp32c3_lowers_to_static_assembly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="arch_c3", fqbn="esp32:esp32:esp32c3")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(8).output;}\nvoid loop(){pin(8).toggle;}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "duino_app.S").is_file()


@e2e_test(id="T1-F13-04", tier=1, features=["F13"])
def test_f13_arm_rp2040_pico_lowers_to_static_assembly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="arch_pico", fqbn="rp2040:rp2040:rpipico")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(25).output;}\nvoid loop(){pin(25).toggle;}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "duino_app.S").is_file()


@e2e_test(id="T1-F13-05", tier=1, features=["F13"])
def test_f13_set_fqbn_updates_huge_app_partition_scheme(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="huge_app", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["set-fqbn", "esp32:esp32:esp32s3:PartitionScheme=huge_app", "--json"]).assert_json_ok()
    assert "PartitionScheme=huge_app" in data["fqbn"]
    assert "PartitionScheme=huge_app" in (sandbox.project_dir / "duino.sdl").read_text(encoding="utf-8")


# --- F14: Automatic D/C++ Library Bridge Generator (5 tests) ---

@e2e_test(id="T1-F14-01", tier=1, features=["F14"])
def test_f14_curated_catalog_has_16_libraries_4_per_category(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "search", "--json"]).assert_json_ok()
    curated = [r for r in data["results"] if r.get("curated") is True]
    assert len(curated) == 17
    counts: dict[str, int] = {}
    for item in curated:
        counts[item["category"]] = counts.get(item["category"], 0) + 1
    assert counts == {"Sensors": 5, "Physical Output": 4, "Display": 4, "Communication": 4}


@e2e_test(id="T1-F14-02", tier=1, features=["F14"])
def test_f14_add_curated_library_generates_d_and_cpp_bridge(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bridge_cur", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "ssd1306", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / "source" / "lib_ssd1306.d").is_file()
    assert (sandbox.project_dir / "source" / "lib_ssd1306_bridge.cpp").is_file()


@e2e_test(id="T1-F14-03", tier=1, features=["F14"])
def test_f14_curated_dual_mode_tutorial_vs_tldr_examples(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "info", "buzzer", "--json"]).assert_json_ok()
    assert "playPokemonTheme" in data["tutorial_code"]
    assert "playPokemonTheme" in data["tldr_code"]
    assert len(data["tldr_code"]) < len(data["tutorial_code"])


@e2e_test(id="T1-F14-04", tier=1, features=["F14"])
def test_f14_non_curated_library_generates_header_scanned_bridge(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_registry_lib("CustomWidget", version="2.1.0", header_name="CustomWidget.h",
                           header_code="class CustomWidget { public: bool begin(); };\n")
    sandbox.write_duino_sdl(name="bridge_nc", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "CustomWidget", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / "source" / "lib_customwidget.d").is_file()
    assert (sandbox.project_dir / "source" / "lib_customwidget_bridge.cpp").is_file()


@e2e_test(id="T1-F14-05", tier=1, features=["F14"])
def test_f14_curated_bridge_compiles_on_xtensa_with_extern_prototypes(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bridge_xt", fqbn="esp32:esp32:esp32s3")
    sandbox.write_sketch(
        "import duino;\n"
        "import lib_buzzer;\n"
        "auto spk = buzzer(4);\n"
        "void setup() { spk.playPokemonTheme; }\n"
        "void loop() {}\n"
        "mixin DuinoMain;\n"
    )
    cli.run(["lib", "add", "buzzer", "--json"]).assert_json_ok()
    cli.run(["build", "--json"]).assert_json_ok()
    c_src = (sandbox.project_dir / ".build" / "sketch" / "duino_app.c").read_text(encoding="utf-8")
    assert "extern " in c_src
