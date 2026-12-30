"""Tier 2 Boundary & Error Injection Tests — F15..F17 Library CLI, Deps & Resolver Boundaries (15 tests)."""

from __future__ import annotations

from framework import CliRunner, DuinoSandbox, HardwareMockEnv, e2e_test


# --- F15 Boundaries (5 tests) ---

@e2e_test(id="T2-F15-01", tier=2, features=["F15"])
def test_t2_f15_lib_add_without_project_fails_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    cli.run(["lib", "add", "servo", "--json"]).assert_failed()


@e2e_test(id="T2-F15-02", tier=2, features=["F15"])
def test_t2_f15_lib_remove_nonexistent_library_fails_or_noops_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="rm_none", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["lib", "remove", "DoesNotExistXYZ", "--json"])
    assert res.json() is not None


@e2e_test(id="T2-F15-03", tier=2, features=["F15"])
def test_t2_f15_lib_info_unknown_library_returns_json_error(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    res = cli.run(["lib", "info", "TotallyUnknownLib99999", "--json"]).assert_failed()
    res.assert_json_error()


@e2e_test(id="T2-F15-04", tier=2, features=["F15"])
def test_t2_f15_lib_list_on_empty_project_returns_empty_array(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="ls_empty", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    data = cli.run(["lib", "list", "--json"]).assert_json_ok()
    assert data["libraries"] == []


@e2e_test(id="T2-F15-05", tier=2, features=["F15"])
def test_t2_f15_lib_unknown_subcommand_fails_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    cli.run(["lib", "frobnicate", "--json"]).assert_failed()


# --- F16 Boundaries (5 tests) ---

@e2e_test(id="T2-F16-01", tier=2, features=["F16"])
def test_t2_f16_local_path_nonexistent_dir_fails_cleanly(sandbox: DuinoSandbox, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="bad_path", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "GhostLib", "--path", str(sandbox.root / "missing_dir"), "--json"]).assert_failed()


@e2e_test(id="T2-F16-02", tier=2, features=["F16"])
def test_t2_f16_duplicate_lib_add_is_idempotent_in_config(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(name="dup_lib", fqbn="arduino:avr:uno")
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    listed = cli.run(["lib", "list", "--json"]).assert_json_ok()
    assert len(listed["libraries"]) == 1


@e2e_test(id="T2-F16-03", tier=2, features=["F16"])
def test_t2_f16_lib_add_and_remove_in_inline_sketch_format(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_inline_sketch(
        "import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n",
        metadata={"name": "inl_lib", "fqbn": "arduino:avr:uno", "hardware_id": "any"},
    )
    cli.run(["lib", "add", "servo", "--json"]).assert_json_ok()
    assert len(cli.run(["lib", "list", "--json"]).assert_json_ok()["libraries"]) == 1
    cli.run(["lib", "remove", "servo", "--json"]).assert_json_ok()
    assert len(cli.run(["lib", "list", "--json"]).assert_json_ok()["libraries"]) == 0


@e2e_test(id="T2-F16-04", tier=2, features=["F16"])
def test_t2_f16_lib_search_empty_query_skips_slow_arduino_cli_registry(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.clear_calls()
    cli.run(["lib", "search", "--category", "Sensors", "--json"]).assert_json_ok()
    search_calls = [c for c in mocks.get_calls("arduino-cli") if "lib" in c["argv"] and "search" in c["argv"]]
    assert len(search_calls) == 0


@e2e_test(id="T2-F16-05", tier=2, features=["F16"])
def test_t2_f16_lib_search_with_query_queries_arduino_cli_registry(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.add_registry_lib("FastLED", version="3.6.0")
    mocks.clear_calls()
    data = cli.run(["lib", "search", "FastLED", "--json"]).assert_json_ok()
    assert any(r["name"] == "FastLED" for r in data["results"])


# --- F17 Boundaries (5 tests) ---

@e2e_test(id="T2-F17-01", tier=2, features=["F17"])
def test_t2_f17_build_handles_injected_lib_install_failure_gracefully(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.inject_failure("arduino-cli", "lib", returncode=1, stderr="registry offline")
    sandbox.write_duino_sdl(name="res_fail", fqbn="arduino:avr:uno", libs={"BrokenLib": "1.0.0"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"])
    assert res.json() is not None


@e2e_test(id="T2-F17-02", tier=2, features=["F17"])
def test_t2_f17_build_handles_missing_local_path_dep_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    sandbox.write_duino_sdl(
        name="res_miss_path",
        fqbn="arduino:avr:uno",
        extra_lines=[f'lib_path "MissingLocal" "{sandbox.root}/does_not_exist"'],
    )
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"])
    assert res.json() is not None


@e2e_test(id="T2-F17-03", tier=2, features=["F17"])
def test_t2_f17_build_handles_invalid_git_url_cleanly(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.inject_failure("git", "clone", returncode=128, stderr="fatal: repository not found")
    sandbox.write_duino_sdl(
        name="res_bad_git",
        fqbn="arduino:avr:uno",
        extra_lines=['lib_git "BadGit" "file:///no/such/repo.git" "main"'],
    )
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    res = cli.run(["build", "--json"])
    assert res.json() is not None


@e2e_test(id="T2-F17-04", tier=2, features=["F17"])
def test_t2_f17_already_installed_registry_lib_not_reinstalled(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    mocks.install_lib("CachedLib", version="1.0.0")
    mocks.clear_calls()
    sandbox.write_duino_sdl(name="res_cached", fqbn="arduino:avr:uno", libs={"CachedLib": "1.0.0"})
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    install_calls = [c for c in mocks.get_calls("arduino-cli") if "lib" in c["argv"] and "install" in c["argv"]]
    assert len(install_calls) == 0


@e2e_test(id="T2-F17-05", tier=2, features=["F17"])
def test_t2_f17_git_dep_reused_when_already_cloned(sandbox: DuinoSandbox, mocks: HardwareMockEnv, cli: CliRunner) -> None:
    repo = mocks.create_bare_git_repo("ReuseGit", tag="v1.0.0")
    sandbox.write_duino_sdl(
        name="res_reuse",
        fqbn="arduino:avr:uno",
        extra_lines=[f'lib_git "ReuseGit" "{repo}" "v1.0.0"'],
    )
    sandbox.write_sketch("import duino;\nvoid setup(){}\nvoid loop(){}\nmixin DuinoMain;\n")
    cli.run(["build", "--json"]).assert_json_ok()
    mocks.clear_calls()
    cli.run(["build", "--json"]).assert_json_ok()
    clone_calls = [c for c in mocks.get_calls("git") if "clone" in c["argv"]]
    assert len(clone_calls) == 0
