"""Tier 2 Boundary & Error Injection Tests — F18..F21 GUI Theme, Syntax & Lib Manager Boundaries (20 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F18 Boundaries (5 tests) ---

@e2e_test(id="T2-F18-01", tier=2, features=["F18"])
def test_t2_f18_non_omarchy_desktop_launches_without_colors_toml(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    # No colors.toml created in sandbox.omarchy_theme_dir (simulates KDE/XFCE)
    sandbox.write_duino_sdl(name="kde_env")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F18-02", tier=2, features=["F18"])
def test_t2_f18_corrupted_custom_theme_json_ignored_without_crash(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    tdir = sandbox.home_dir / ".config" / "Duino" / "themes"
    tdir.mkdir(parents=True, exist_ok=True)
    (tdir / "broken.json").write_text("{ not valid json", encoding="utf-8")
    sandbox.write_duino_sdl(name="bad_th")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F18-03", tier=2, features=["F18"])
def test_t2_f18_unrecognized_json_object_in_themes_dir_ignored(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    tdir = sandbox.home_dir / ".config" / "Duino" / "themes"
    tdir.mkdir(parents=True, exist_ok=True)
    (tdir / "random.json").write_text('{"foo": "bar"}', encoding="utf-8")
    sandbox.write_duino_sdl(name="rnd_th")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F18-04", tier=2, features=["F18"])
def test_t2_f18_saved_omarchy_live_falls_back_cleanly_on_non_omarchy(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=omarchy-live\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="om_fb")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F18-05", tier=2, features=["F18"])
def test_t2_f18_corrupted_omarchy_colors_toml_handled_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.omarchy_theme_dir.mkdir(parents=True, exist_ok=True)
    (sandbox.omarchy_theme_dir / "colors.toml").write_text("accent = not_a_hex\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="bad_om")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


# --- F19 Boundaries (5 tests) ---

@e2e_test(id="T2-F19-01", tier=2, features=["F19"])
def test_t2_f19_gui_handles_unclosed_multiline_dlang_comments(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="hl_unclosed")
    sandbox.write_sketch("/* unclosed block comment\n/+ unclosed nested\nvoid setup(){}\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F19-02", tier=2, features=["F19"])
def test_t2_f19_gui_handles_empty_sketch_file(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="hl_empty")
    sandbox.write_sketch("")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F19-03", tier=2, features=["F19"])
def test_t2_f19_gui_handles_large_sketch_file_smoothly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="hl_big")
    lines = ["import duino;", "void setup() {"] + [f"    pin({i % 20}).output;" for i in range(400)] + ["}", "void loop() {}", "mixin DuinoMain;"]
    sandbox.write_sketch("\n".join(lines) + "\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F19-04", tier=2, features=["F19"])
def test_t2_f19_gui_handles_unicode_strings_in_sketch(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="hl_uni")
    sandbox.write_sketch('import duino;\nvoid setup(){ serial(115200).println("⚡ café 日本語"); }\nvoid loop(){}\nmixin DuinoMain;\n')
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F19-05", tier=2, features=["F19"])
def test_t2_f19_qml_autocomplete_suppresses_reopen_on_tab_and_dismisses_on_click(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "suppressNextCompletion" in qml
    assert "onPressed: completionItems = []" in qml


# --- F20 Boundaries (5 tests) ---

@e2e_test(id="T2-F20-01", tier=2, features=["F20"])
def test_t2_f20_unknown_saved_theme_id_falls_back_to_duino_dark(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=nonexistent-theme-999\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="th_unk")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F20-02", tier=2, features=["F20"])
def test_t2_f20_light_theme_saved_in_qsettings_launches_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=duino-light\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="th_lt")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F20-03", tier=2, features=["F20"])
def test_t2_f20_solarized_light_saved_in_qsettings_launches_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=solarized-light\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="th_sol")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F20-04", tier=2, features=["F20"])
def test_t2_f20_empty_theme_value_in_qsettings_handled_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="th_emp")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T2-F20-05", tier=2, features=["F20"])
def test_t2_f20_theme_cpp_strips_jsonc_comments_and_trailing_commas(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/theme.cpp")
    assert "stripJsonCommentsAndTrailingCommas" in src


# --- F21 Boundaries (5 tests) ---

@e2e_test(id="T2-F21-01", tier=2, features=["F21"])
def test_t2_f21_qml_has_wider_splitview_handles_for_easy_grab(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "implicitWidth: 7" in qml and "SplitHandle.hovered" in qml


@e2e_test(id="T2-F21-02", tier=2, features=["F21"])
def test_t2_f21_qml_editor_scroll_uses_stop_at_bounds_without_600px_floor(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "Flickable.StopAtBounds" in qml
    assert "Math.max(600, win.width - 340)" not in qml


@e2e_test(id="T2-F21-03", tier=2, features=["F21"])
def test_t2_f21_qml_serial_monitor_tab_has_inline_start_stop_and_no_top_monitor_btn(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert 'qsTr("■ Stop")' in qml and 'qsTr("▶ Start")' in qml
    assert 'qsTr("Stop Monitor")' not in qml


@e2e_test(id="T2-F21-04", tier=2, features=["F21"])
def test_t2_f21_qml_output_has_copy_button_and_context_menu(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "id: copyOutputBtn" in qml
    assert "id: outputContextMenu" in qml


@e2e_test(id="T2-F21-05", tier=2, features=["F21"])
def test_t2_f21_qml_brand_lockup_uses_v10_chip_and_uino_pcb_traces(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "qrc:/assets/duino-icon.png" in qml
    assert "id: uinoTracesCanvas" in qml
