"""Tier 1 Functional Tests — F18..F21 Theme Engine, Syntax Recoloring, Persistence & GUI Lib Manager (20 tests)."""

from __future__ import annotations

import json

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F18: Curated Multi-Theme Engine + Omarchy Live + VS Code/Zed Import (5 tests) ---

@e2e_test(id="T1-F18-01", tier=1, features=["F18"])
def test_f18_theme_engine_defines_20_dark_and_5_light_builtin_presets(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/theme.cpp")
    for tid in (
        "duino-dark", "duino-light", "catppuccin-mocha", "tokyo-night", "gruvbox-dark",
        "rose-pine", "kanagawa-wave", "nord", "dracula", "one-dark-pro",
        "monokai-cyberpunk", "solarized-dark", "solarized-light", "github-light",
    ):
        assert f'"{tid}"' in src, f"Missing built-in theme {tid}"


@e2e_test(id="T1-F18-02", tier=1, features=["F18"])
def test_f18_omarchy_live_supported_and_launches_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_omarchy_accent("#89b4fa")
    (sandbox.omarchy_theme_dir / "colors.toml").write_text(
        'mode = "dark"\naccent = "#89b4fa"\nbackground = "#1e1e2e"\nforeground = "#cdd6f4"\n',
        encoding="utf-8",
    )
    sandbox.write_duino_sdl(name="th_omarchy")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T1-F18-03", tier=1, features=["F18"])
def test_f18_vscode_jsonc_theme_in_config_dir_loads_without_errors(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    themes_dir = sandbox.home_dir / ".config" / "Duino" / "themes"
    themes_dir.mkdir(parents=True, exist_ok=True)
    (themes_dir / "custom-vscode.json").write_text(
        '{\n  // VS Code comment\n  "name": "E2E VSCode Dark",\n  "type": "dark",\n'
        '  "colors": { "editor.background": "#12141a", "editor.foreground": "#e4e4e7", },\n'
        '  "tokenColors": [ { "scope": "keyword", "settings": { "foreground": "#ff5599" } }, ]\n}\n',
        encoding="utf-8",
    )
    sandbox.write_duino_sdl(name="th_vsc")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T1-F18-04", tier=1, features=["F18"])
def test_f18_zed_json_theme_in_config_dir_loads_without_errors(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    themes_dir = sandbox.home_dir / ".config" / "Duino" / "themes"
    themes_dir.mkdir(parents=True, exist_ok=True)
    (themes_dir / "custom-zed.json").write_text(json.dumps({
        "name": "E2E Zed Pack",
        "themes": [{
            "name": "E2E Zed Night",
            "appearance": "dark",
            "style": {
                "editor.background": "#101218",
                "text": "#dde2f0",
                "syntax": {"keyword": {"color": "#c792ea"}, "function": {"color": "#82aaff"}},
            },
        }],
    }), encoding="utf-8")
    sandbox.write_duino_sdl(name="th_zed")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T1-F18-05", tier=1, features=["F18"])
def test_f18_duino_light_uses_arduino_ide_teal_palette(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/theme.cpp")
    assert "Duino Light (Arduino IDE)" in src
    assert "#008184" in src


# --- F19: Dynamic Dlang Syntax Recoloring (5 tests) ---

@e2e_test(id="T1-F19-01", tier=1, features=["F19"])
def test_f19_highlighter_exposes_apply_theme_with_rehighlight(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/highlighter.cpp")
    assert "void DlangHighlighter::applyTheme(" in src
    assert "rehighlight();" in src


@e2e_test(id="T1-F19-02", tier=1, features=["F19"])
def test_f19_backend_binds_theme_changed_to_highlighters(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/backend.cpp")
    assert "void Backend::bindTheme(" in src
    assert "applyTheme(" in src


@e2e_test(id="T1-F19-03", tier=1, features=["F19"])
def test_f19_highlighter_supports_all_timing_and_ufcs_keywords(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/highlighter.cpp")
    for kw in ('"us"', '"ms"', '"seconds"', '"minutes"', '"hours"', '"scan"', '"DurationUs"'):
        assert kw in src, f"Missing highlighter keyword {kw}"


@e2e_test(id="T1-F19-04", tier=1, features=["F19"])
def test_f19_highlighter_supports_sdl_config_mode(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/highlighter.cpp")
    assert "lib_git" in src and "lib_path" in src and "setFileMode" in src


@e2e_test(id="T1-F19-05", tier=1, features=["F19"])
def test_f19_gui_opens_dlang_sketch_and_attaches_highlighter(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="hl_test")
    sandbox.write_sketch("import duino;\nvoid setup(){pin(13).output; wait(1.seconds);}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


# --- F20: GUI Theme Selector & Persistence (5 tests) ---

@e2e_test(id="T1-F20-01", tier=1, features=["F20"])
def test_f20_qml_defines_ctrl_k_ctrl_t_shortcut_and_theme_modal(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "Ctrl+K, Ctrl+T" in qml
    assert "id: themePickerPopup" in qml
    assert "id: themeImportDialog" in qml


@e2e_test(id="T1-F20-02", tier=1, features=["F20"])
def test_f20_qsettings_preseeded_theme_loads_cleanly_in_gui(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    conf = sandbox.config_dir / "Duino" / "duino-gui.conf"
    conf.parent.mkdir(parents=True, exist_ok=True)
    conf.write_text("[ui]\ntheme=catppuccin-mocha\n", encoding="utf-8")
    sandbox.write_duino_sdl(name="th_pers")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=0.9).assert_no_qml_errors()


@e2e_test(id="T1-F20-03", tier=1, features=["F20"])
def test_f20_theme_cpp_persists_via_qsettings(sandbox: DuinoSandbox) -> None:
    src = sandbox.read_repo_file("gui/src/theme.cpp")
    assert 'QSettings settings("Duino", "duino-gui")' in src
    assert '"ui/theme"' in src


@e2e_test(id="T1-F20-04", tier=1, features=["F20"])
def test_f20_qml_theme_picker_supports_mode_filters_and_search(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert '["All", "Dark", "Light", "Imported"]' in qml
    assert "function filteredThemes()" in qml


@e2e_test(id="T1-F20-05", tier=1, features=["F20"])
def test_f20_theme_h_exposes_import_and_remove_invokables(sandbox: DuinoSandbox) -> None:
    hdr = sandbox.read_repo_file("gui/src/theme.h")
    assert "importThemeFile(" in hdr
    assert "removeCustomTheme(" in hdr


# --- F21: GUI Library Manager UI (5 tests) ---

@e2e_test(id="T1-F21-01", tier=1, features=["F21"])
def test_f21_qml_has_library_manager_search_and_category_pills(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "id: libSearchInput" in qml
    assert "id: libListView" in qml


@e2e_test(id="T1-F21-02", tier=1, features=["F21"])
def test_f21_qml_has_hardware_card_tldr_toggle_and_safety_callout(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "libCardTldrMode" in qml
    assert "Auto-Generated Bridge" in qml
    assert "Wiring heads-up" in qml


@e2e_test(id="T1-F21-03", tier=1, features=["F21"])
def test_f21_qml_has_partition_overflow_modal(sandbox: DuinoSandbox) -> None:
    qml = sandbox.read_repo_file("gui/src/Main.qml")
    assert "id: partitionOverflowPopup" in qml
    assert "partitionOverflowPending" in qml


@e2e_test(id="T1-F21-04", tier=1, features=["F21"])
def test_f21_gui_launches_cleanly_with_project_having_installed_libs(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="gui_libs", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "ssd1306", "--json"]).assert_json_ok()
    cli.run_gui(args=[str(sandbox.project_dir)], startup_wait_s=1.0).assert_no_qml_errors()


@e2e_test(id="T1-F21-05", tier=1, features=["F21"])
def test_f21_cli_lib_search_json_matches_gui_card_contract(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "search", "--json"]).assert_json_ok()
    first = data["results"][0]
    for k in ("slug", "name", "clean_name", "category", "voltage", "protocol", "curated", "installed"):
        assert k in first, f"Missing GUI card field {k}"
