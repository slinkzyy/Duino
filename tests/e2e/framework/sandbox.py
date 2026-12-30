"""Isolated temporary workspace sandbox for Duino E2E tests (pure Python 3 stdlib)."""

from __future__ import annotations

import json
import os
import tempfile
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Any

LAST_INIT_FILE = Path("/tmp/.duino_last_init_dir")

DEFAULT_SKETCH_D = """\
module sketch;

import duino;

@nogc nothrow:

auto led = pin(13);

void setup() {
    led.output;
}

void loop() {
    if (every(500.ms)) {
        led.toggle;
    }
}

mixin DuinoMain;
"""


class DuinoSandbox:
    """Context manager providing an isolated filesystem and environment for Duino tests."""

    def __init__(self, repo_root: Path | str | None = None) -> None:
        default_root = Path(__file__).resolve().parent.parent.parent.parent
        self.repo_root: Path = Path(repo_root).resolve() if repo_root else default_root
        self._tmpdir: tempfile.TemporaryDirectory[str] | None = None
        self._root: Path | None = None
        self._env: dict[str, str] = {}
        self._cleanup_callbacks: list[Callable[[], None]] = []
        self._prev_last_init: tuple[bool, bytes | None] = (False, None)

    def __enter__(self) -> DuinoSandbox:
        if LAST_INIT_FILE.exists():
            try:
                self._prev_last_init = (True, LAST_INIT_FILE.read_bytes())
            except OSError:
                self._prev_last_init = (False, None)
        else:
            self._prev_last_init = (False, None)

        self._tmpdir = tempfile.TemporaryDirectory(prefix="duino_e2e_")
        self._root = Path(self._tmpdir.name)

        for d in (
            self.project_dir,
            self.home_dir,
            self.mock_bin_dir,
            self.config_dir,
            self.data_dir,
            self.cache_dir,
            self.state_dir,
            self.mounts_dir,
            self.repos_dir,
            self.omarchy_theme_dir,
        ):
            d.mkdir(parents=True, exist_ok=True)

        self._env = self._build_env()
        return self

    def __exit__(self, exc_type: Any, exc_val: Any, exc_tb: Any) -> None:
        self.cleanup()

    def cleanup(self) -> None:
        for cb in reversed(self._cleanup_callbacks):
            try:
                cb()
            except Exception:
                pass
        self._cleanup_callbacks.clear()

        existed, content = self._prev_last_init
        try:
            if existed and content is not None:
                LAST_INIT_FILE.write_bytes(content)
            elif not existed and LAST_INIT_FILE.exists():
                LAST_INIT_FILE.unlink()
        except OSError:
            pass

        if self._tmpdir is not None:
            self._tmpdir.cleanup()
            self._tmpdir = None
            self._root = None

    def register_cleanup(self, fn: Callable[[], None]) -> None:
        self._cleanup_callbacks.append(fn)

    def _require_root(self) -> Path:
        if self._root is None:
            raise RuntimeError("DuinoSandbox must be entered as a context manager before use")
        return self._root

    @property
    def root(self) -> Path:
        return self._require_root()

    @property
    def project_dir(self) -> Path:
        return self._require_root() / "project"

    @property
    def home_dir(self) -> Path:
        return self._require_root() / "home"

    @property
    def mock_bin_dir(self) -> Path:
        return self._require_root() / "mock_bin"

    @property
    def config_dir(self) -> Path:
        return self._require_root() / "xdg_config"

    @property
    def data_dir(self) -> Path:
        return self._require_root() / "xdg_data"

    @property
    def cache_dir(self) -> Path:
        return self._require_root() / "xdg_cache"

    @property
    def state_dir(self) -> Path:
        return self._require_root() / "xdg_state"

    @property
    def mounts_dir(self) -> Path:
        return self._require_root() / "mounts"

    @property
    def repos_dir(self) -> Path:
        return self._require_root() / "repos"

    @property
    def omarchy_theme_dir(self) -> Path:
        return self.home_dir / ".local" / "state" / "omarchy" / "current" / "theme"

    @property
    def duino_bin(self) -> Path:
        return self.repo_root / "bin" / "duino"

    @property
    def duino_gui_bin(self) -> Path:
        return self.repo_root / "gui" / "build" / "duino-gui"

    @property
    def env(self) -> dict[str, str]:
        self._require_root()
        return self._env

    @property
    def gui_env(self) -> dict[str, str]:
        """Return isolated headless Qt environment safe from host GTK/Wayland/Hyprland bleed."""
        env_copy = dict(self.env)
        env_copy["QT_QPA_PLATFORM"] = "offscreen"
        env_copy["QT_QPA_PLATFORMTHEME"] = ""
        env_copy["QT_IM_MODULE"] = ""
        for var in ("HYPRLAND_INSTANCE_SIGNATURE", "DISPLAY", "WAYLAND_DISPLAY"):
            env_copy.pop(var, None)
        return env_copy

    def _build_env(self) -> dict[str, str]:
        env = dict(os.environ)
        for leaked_var in (
            "DUINO_ARDUINO_CLI",
            "NO_COLOR",
            "DUINO_MOCK_STATE",
            "DUINO_MOCK_LOG",
            "DUINO_MOCK_DEV_DIR",
            "LD_PRELOAD",
        ):
            env.pop(leaked_var, None)
        env["HOME"] = str(self.home_dir)
        env["XDG_CONFIG_HOME"] = str(self.config_dir)
        env["XDG_DATA_HOME"] = str(self.data_dir)
        env["XDG_CACHE_HOME"] = str(self.cache_dir)
        env["XDG_STATE_HOME"] = str(self.state_dir)
        env["DUINO_HOME"] = str(self.repo_root)
        env["ARDUINO_DIRECTORIES_DATA"] = str(self.data_dir / "arduino15")
        env["ARDUINO_DIRECTORIES_USER"] = str(self.home_dir / "Arduino")
        env["ARDUINO_DIRECTORIES_DOWNLOADS"] = str(self.cache_dir / "arduino_downloads")
        env["PATH"] = f"{self.mock_bin_dir}:{os.environ.get('PATH', '')}"
        lang = os.environ.get("LANG", "")
        if "utf-8" not in lang.lower() and "utf8" not in lang.lower():
            lang = "C.UTF-8"
        env["LANG"] = lang
        lc_all = os.environ.get("LC_ALL", "")
        if lc_all and ("utf-8" not in lc_all.lower() and "utf8" not in lc_all.lower()):
            env["LC_ALL"] = "C.UTF-8"
        elif not lc_all:
            env["LC_ALL"] = lang
        env["TERM"] = "xterm-256color"
        return env

    def read_last_init_dir(self) -> str | None:
        if not LAST_INIT_FILE.exists():
            return None
        try:
            text = LAST_INIT_FILE.read_text(encoding="utf-8", errors="replace").strip()
            return text if text else None
        except OSError:
            return None

    def read_repo_file(self, rel_path: str) -> str:
        return (self.repo_root / rel_path).read_text(encoding="utf-8")

    def write_duino_sdl(
        self,
        name: str = "blink",
        board_name: str = "Arduino Uno",
        fqbn: str = "arduino:avr:uno",
        hardware_id: str = "any",
        port: str = "auto",
        source: str = "source/sketch.d",
        baud: int = 115200,
        libs: Mapping[str, str] | Sequence[tuple[str, str] | str] | None = None,
        extra_lines: Sequence[str] | None = None,
        target_dir: Path | str | None = None,
    ) -> Path:
        dest_dir = Path(target_dir) if target_dir is not None else self.project_dir
        dest_dir.mkdir(parents=True, exist_ok=True)
        lines = [
            "// Duino Project Configuration",
            f'name "{name}"',
            f'board_name "{board_name}"',
            f'fqbn "{fqbn}"',
            f'hardware_id "{hardware_id}"',
            f'port "{port}"',
            f'source "{source}"',
            f"baud {int(baud)}",
        ]
        if libs:
            if isinstance(libs, Mapping):
                for lib_name, lib_ver in libs.items():
                    lines.append(f'lib "{lib_name}" "{lib_ver}"')
            else:
                for entry in libs:
                    if isinstance(entry, tuple):
                        lines.append(f'lib "{entry[0]}" "{entry[1]}"')
                    else:
                        lines.append(f'lib "{entry}" ""')
        if extra_lines:
            lines.extend(extra_lines)

        sdl_path = dest_dir / "duino.sdl"
        sdl_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return sdl_path

    def write_duino_json(
        self,
        config: dict[str, Any],
        target_dir: Path | str | None = None,
    ) -> Path:
        dest_dir = Path(target_dir) if target_dir is not None else self.project_dir
        dest_dir.mkdir(parents=True, exist_ok=True)
        json_path = dest_dir / "duino.json"
        json_path.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")
        return json_path

    def write_sketch(
        self,
        content: str,
        rel_path: str = "source/sketch.d",
        target_dir: Path | str | None = None,
    ) -> Path:
        dest_dir = Path(target_dir) if target_dir is not None else self.project_dir
        sketch_path = dest_dir / rel_path
        sketch_path.parent.mkdir(parents=True, exist_ok=True)
        sketch_path.write_text(content, encoding="utf-8")
        return sketch_path

    def write_inline_sketch(
        self,
        content: str,
        rel_path: str = "source/sketch.d",
        metadata: Mapping[str, Any] | None = None,
        target_dir: Path | str | None = None,
    ) -> Path:
        header_lines: list[str] = []
        if metadata:
            for key, val in metadata.items():
                if isinstance(val, str):
                    header_lines.append(f'// @duino: {key}="{val}"')
                else:
                    header_lines.append(f"// @duino: {key}={val}")
        full_content = ("\n".join(header_lines) + "\n\n" + content) if header_lines else content
        return self.write_sketch(full_content, rel_path=rel_path, target_dir=target_dir)

    def create_local_c_lib(
        self,
        name: str,
        header_name: str,
        header_code: str,
        cpp_code: str | None = None,
    ) -> Path:
        lib_dir = self.repos_dir / "local_libs" / name
        src_dir = lib_dir / "src"
        src_dir.mkdir(parents=True, exist_ok=True)
        (lib_dir / "library.properties").write_text(
            f"name={name}\nversion=1.0.0\nauthor=DuinoTest\nparagraph=Local test C library\n",
            encoding="utf-8",
        )
        (src_dir / header_name).write_text(header_code, encoding="utf-8")
        if cpp_code is not None:
            cpp_stem = Path(header_name).stem
            (src_dir / f"{cpp_stem}.cpp").write_text(cpp_code, encoding="utf-8")
        return lib_dir

    def write_c_library_project(
        self,
        name: str = "c_bridge_proj",
        header_name: str = "my_c_lib.h",
        header_code: str = "",
        cpp_code: str | None = None,
        sketch_content: str | None = None,
        fqbn: str = "arduino:avr:uno",
        board_name: str = "Arduino Uno",
        hardware_id: str = "any",
        port: str = "auto",
        libs: Mapping[str, str] | Sequence[tuple[str, str] | str] | None = None,
        target_dir: Path | str | None = None,
    ) -> Path:
        dest_dir = Path(target_dir) if target_dir is not None else self.project_dir
        self.write_duino_sdl(
            name=name,
            board_name=board_name,
            fqbn=fqbn,
            hardware_id=hardware_id,
            port=port,
            source="source/sketch.d",
            libs=libs,
            target_dir=dest_dir,
        )
        src_dir = dest_dir / "source"
        src_dir.mkdir(parents=True, exist_ok=True)
        if header_code:
            (src_dir / header_name).write_text(header_code, encoding="utf-8")
        if cpp_code is not None:
            cpp_stem = Path(header_name).stem
            (src_dir / f"{cpp_stem}.cpp").write_text(cpp_code, encoding="utf-8")
        self.write_sketch(
            sketch_content if sketch_content is not None else DEFAULT_SKETCH_D,
            rel_path="source/sketch.d",
            target_dir=dest_dir,
        )
        return dest_dir

    def create_fake_mount(
        self,
        label: str = "CIRCUITPY",
        files: Mapping[str, str] | None = None,
    ) -> Path:
        mount_path = self.mounts_dir / label
        mount_path.mkdir(parents=True, exist_ok=True)
        if files:
            for rel, content in files.items():
                fp = mount_path / rel
                fp.parent.mkdir(parents=True, exist_ok=True)
                fp.write_text(content, encoding="utf-8")
        return mount_path

    def write_omarchy_accent(self, hex_color: str) -> Path:
        self.omarchy_theme_dir.mkdir(parents=True, exist_ok=True)
        colors_toml = self.omarchy_theme_dir / "colors.toml"
        colors_toml.write_text(f'accent = "{hex_color}"\n', encoding="utf-8")
        return colors_toml

    def find_qsettings_files(self) -> list[Path]:
        if not self.config_dir.exists():
            return []
        return sorted(self.config_dir.rglob("*.conf"))
