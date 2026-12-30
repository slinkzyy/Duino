"""Tier 1 Functional Tests — F15..F17 Dub-Like Library CLI, Registry/Git/Path Deps & Auto-Resolver (15 tests)."""

from __future__ import annotations

import json

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F15: Dub-Like Library CLI Hierarchy (5 tests) ---

@e2e_test(id="T1-F15-01", tier=1, features=["F15"])
def test_f15_lib_search_filters_by_category(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "search", "--category", "Display", "--json"]).assert_json_ok()
    assert len(data["results"]) == 4
    assert all(r["category"] == "Display" for r in data["results"])


@e2e_test(id="T1-F15-02", tier=1, features=["F15"])
def test_f15_lib_add_and_list_roundtrip(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="lib_rt", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "dht", "--json"]).assert_json_ok()
    listed = cli.run(["lib", "list", "--json"]).assert_json_ok()
    names = [x["name"].lower() for x in listed["libraries"]]
    assert any("dht" in n for n in names)


@e2e_test(id="T1-F15-03", tier=1, features=["F15"])
def test_f15_lib_remove_prunes_from_config(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="lib_rm", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    cli.run(["lib", "remove", "servo", "--json"]).assert_json_ok()
    listed = cli.run(["lib", "list", "--json"]).assert_json_ok()
    assert len(listed["libraries"]) == 0


@e2e_test(id="T1-F15-04", tier=1, features=["F15"])
def test_f15_lib_info_returns_metadata_and_examples(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    data = cli.run(["lib", "info", "lora", "--json"]).assert_json_ok()
    assert data["slug"] == "lora"
    assert "3.3V ONLY" in data["voltage"]
    assert len(data["tutorial_code"]) > 0


@e2e_test(id="T1-F15-05", tier=1, features=["F15"])
def test_f15_lib_update_runs_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="lib_up", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    cli.run(["lib", "update", "--json"]).assert_json_ok()


# --- F16: Arduino Registry, Git & Local Path Dependencies (5 tests) ---

@e2e_test(id="T1-F16-01", tier=1, features=["F16"])
def test_f16_registry_lib_saved_to_duino_sdl(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="dep_reg", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "bme280", "--json"]).assert_json_ok()
    sdl = (sandbox.project_dir / "duino.sdl").read_text(encoding="utf-8")
    assert 'lib "Adafruit BME280 Library"' in sdl


@e2e_test(id="T1-F16-02", tier=1, features=["F16"])
def test_f16_git_dependency_saved_to_duino_sdl(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    repo = mocks.create_bare_git_repo("MyGitSensor", tag="v1.0.0")
    sandbox.write_duino_sdl(name="dep_git", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "MyGitSensor", "--git", str(repo), "--tag", "v1.0.0", "--json"]).assert_json_ok()
    sdl = (sandbox.project_dir / "duino.sdl").read_text(encoding="utf-8")
    assert "lib_git" in sdl and "MyGitSensor" in sdl


@e2e_test(id="T1-F16-03", tier=1, features=["F16"])
def test_f16_local_path_dependency_saved_to_duino_sdl(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    local_dir = sandbox.create_local_c_lib("LocalMotor", "LocalMotor.h", "#pragma once\nint motor_ok();\n")
    sandbox.write_duino_sdl(name="dep_path", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "LocalMotor", "--path", str(local_dir), "--json"]).assert_json_ok()
    sdl = (sandbox.project_dir / "duino.sdl").read_text(encoding="utf-8")
    assert "lib_path" in sdl and "LocalMotor" in sdl


@e2e_test(id="T1-F16-04", tier=1, features=["F16"])
def test_f16_registry_lib_saved_to_duino_json(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_json({"name": "dep_j", "fqbn": "arduino:avr:uno", "hardware_id": "any", "source": "source/sketch.d"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    saved = json.loads((sandbox.project_dir / "duino.json").read_text(encoding="utf-8"))
    assert "libs" in saved and len(saved["libs"]) >= 1


@e2e_test(id="T1-F16-05", tier=1, features=["F16"])
def test_f16_top_level_add_and_remove_shortcuts_work(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="dep_short", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["add", "servo", "--json"]).assert_json_ok()
    cli.run(["remove", "servo", "--json"]).assert_json_ok()
    assert len(cli.run(["lib", "list", "--json"]).assert_json_ok()["libraries"]) == 0


# --- F17: Automatic Library Dependency Resolver (5 tests) ---

@e2e_test(id="T1-F17-01", tier=1, features=["F17"])
def test_f17_build_auto_installs_missing_registry_lib(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_registry_lib("AutoRegLib", version="1.2.3")
    sandbox.write_duino_sdl(name="res_reg", fqbn="arduino:avr:uno", libs={"AutoRegLib": "1.2.3"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    calls = mocks.get_calls("arduino-cli")
    assert any("lib" in c["argv"] and "install" in c["argv"] for c in calls)


@e2e_test(id="T1-F17-02", tier=1, features=["F17"])
def test_f17_build_clones_git_dependency_into_duino_libs(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    repo = mocks.create_bare_git_repo("GitAutoDep", tag="v1.0.0")
    sandbox.write_duino_sdl(
        name="res_git",
        fqbn="arduino:avr:uno",
        extra_lines=[f'lib_git "GitAutoDep" "{repo}" "v1.0.0"'],
    )
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".duino" / "libs" / "gitautodep").is_dir()


@e2e_test(id="T1-F17-03", tier=1, features=["F17"])
def test_f17_build_passes_local_path_library_flag(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    local_dir = sandbox.create_local_c_lib("PathAutoDep", "PathAutoDep.h", "#pragma once\nint p_ok();\n")
    sandbox.write_duino_sdl(
        name="res_path",
        fqbn="arduino:avr:uno",
        extra_lines=[f'lib_path "PathAutoDep" "{local_dir}"'],
    )
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    calls = mocks.get_calls("arduino-cli")
    compile_calls = [c for c in calls if "compile" in c["argv"]]
    assert compile_calls and "--library" in compile_calls[-1]["argv"]


@e2e_test(id="T1-F17-04", tier=1, features=["F17"])
def test_f17_build_copies_cpp_bridge_into_build_sketch(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="res_cpp", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    cli.run(["build", "--json"]).assert_json_ok()
    assert (sandbox.project_dir / ".build" / "sketch" / "lib_servo_bridge.cpp").is_file()


@e2e_test(id="T1-F17-05", tier=1, features=["F17"])
def test_f17_build_compiles_pure_d_local_library(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    d_lib = sandbox.repos_dir / "pure_d_math"
    d_lib.mkdir(parents=True, exist_ok=True)
    (d_lib / "math_helper.d").write_text("module math_helper;\n@nogc nothrow int add2(int x) { return x + 2; }\n", encoding="utf-8")
    sandbox.write_duino_sdl(
        name="res_d",
        fqbn="arduino:avr:uno",
        extra_lines=[f'lib_path "math_helper" "{d_lib}"'],
    )
    sandbox.write_sketch(
        "import duino;\nimport math_helper;\n"
        "void setup(){ if (add2(1) == 3) pin(13).output; }\nvoid loop(){}\nmixin DuinoMain;\n"
    )
    cli.run(["build", "--json"]).assert_json_ok()
