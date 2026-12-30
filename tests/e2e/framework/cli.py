"""Subprocess execution and assertion wrappers for `bin/duino` and `gui/build/duino-gui`."""

from __future__ import annotations

import json
import subprocess
import time
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .sandbox import DuinoSandbox

QML_ERROR_MARKERS = (
    "QQmlApplicationEngine failed to load component",
    "ReferenceError:",
    "TypeError:",
    "Gtk-WARNING",
    "cannot open display",
    "could not connect to display",
    "Could not load the Qt platform plugin",
    "no Qt platform plugin could be initialized",
    "is not installed",
    "is not a type",
    "qrc:/Main.qml:",
)


@dataclass(slots=True)
class CliResult:
    """Captured result from executing `duino` or `duino-gui`."""

    args: list[str]
    returncode: int
    stdout: str
    stderr: str
    duration_ms: float
    timed_out: bool = False
    terminated_cleanly: bool = False

    def _debug_context(self) -> str:
        return (
            f"cmd={self.args!r} rc={self.returncode} timed_out={self.timed_out} "
            f"terminated_cleanly={self.terminated_cleanly}\n"
            f"--- stdout ---\n{self.stdout}\n"
            f"--- stderr ---\n{self.stderr}"
        )

    def json(self) -> Any:
        try:
            return json.loads(self.stdout)
        except json.JSONDecodeError as exc:
            raise AssertionError(
                f"Expected valid JSON on stdout, got JSONDecodeError: {exc}\n{self._debug_context()}"
            ) from exc

    def assert_ok(self) -> CliResult:
        if self.timed_out:
            raise AssertionError(f"Command timed out:\n{self._debug_context()}")
        if self.returncode != 0:
            raise AssertionError(
                f"Expected exit code 0, got {self.returncode}:\n{self._debug_context()}"
            )
        return self

    def assert_failed(self, returncode: int | None = None) -> CliResult:
        if self.timed_out:
            raise AssertionError(f"Command timed out instead of failing:\n{self._debug_context()}")
        if returncode is None:
            if self.returncode == 0:
                raise AssertionError(
                    f"Expected non-zero exit code, got 0:\n{self._debug_context()}"
                )
        elif self.returncode != returncode:
            raise AssertionError(
                f"Expected exit code {returncode}, got {self.returncode}:\n{self._debug_context()}"
            )
        return self

    def assert_json_ok(self) -> dict[str, Any]:
        self.assert_ok()
        data = self.json()
        if not isinstance(data, dict) or data.get("ok") is not True:
            raise AssertionError(
                f"Expected JSON with ok=true, got {data!r}\n{self._debug_context()}"
            )
        return data

    def assert_json_error(self, stage: str | None = None) -> dict[str, Any]:
        data = self.json()
        if not isinstance(data, dict) or data.get("ok") is not False:
            raise AssertionError(
                f"Expected JSON with ok=false, got {data!r}\n{self._debug_context()}"
            )
        if stage is not None and data.get("stage") != stage:
            raise AssertionError(
                f"Expected JSON stage={stage!r}, got {data.get('stage')!r}\n{self._debug_context()}"
            )
        return data

    def assert_stdout_contains(self, text: str) -> CliResult:
        if text not in self.stdout:
            raise AssertionError(
                f"Expected {text!r} in stdout:\n{self._debug_context()}"
            )
        return self

    def assert_stderr_contains(self, text: str) -> CliResult:
        if text not in self.stderr:
            raise AssertionError(
                f"Expected {text!r} in stderr:\n{self._debug_context()}"
            )
        return self

    def assert_no_qml_errors(self) -> CliResult:
        combined = f"{self.stdout}\n{self.stderr}"
        for marker in QML_ERROR_MARKERS:
            if marker in combined:
                raise AssertionError(
                    f"Detected QML/Qt error marker {marker!r}:\n{self._debug_context()}"
                )
        return self


class CliRunner:
    """Executes real `bin/duino` and `gui/build/duino-gui` binaries inside a DuinoSandbox."""

    def __init__(self, sandbox: DuinoSandbox, repo_root: Path | str | None = None) -> None:
        self.sandbox = sandbox
        self.repo_root: Path = Path(repo_root).resolve() if repo_root else sandbox.repo_root
        self._spawned_procs: list[subprocess.Popen[str]] = []
        self.sandbox.register_cleanup(self.cleanup_spawned)

    @property
    def duino_bin(self) -> Path:
        return self.repo_root / "bin" / "duino"

    @property
    def duino_gui_bin(self) -> Path:
        return self.repo_root / "gui" / "build" / "duino-gui"

    def run(
        self,
        args: Sequence[str],
        cwd: Path | str | None = None,
        env: Mapping[str, str] | None = None,
        stdin_text: str | None = None,
        timeout_s: float = 30.0,
    ) -> CliResult:
        if not self.duino_bin.exists():
            raise FileNotFoundError(f"duino binary not found at {self.duino_bin}")

        cmd = [str(self.duino_bin), *args]
        work_dir = str(cwd) if cwd is not None else str(self.sandbox.project_dir)
        run_env = dict(env) if env is not None else dict(self.sandbox.env)

        start = time.monotonic()
        try:
            proc = subprocess.run(
                cmd,
                cwd=work_dir,
                env=run_env,
                input=stdin_text,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout_s,
            )
            duration_ms = (time.monotonic() - start) * 1000.0
            return CliResult(
                args=cmd,
                returncode=proc.returncode,
                stdout=proc.stdout,
                stderr=proc.stderr,
                duration_ms=duration_ms,
                timed_out=False,
                terminated_cleanly=False,
            )
        except subprocess.TimeoutExpired as exc:
            duration_ms = (time.monotonic() - start) * 1000.0
            stdout = exc.stdout if isinstance(exc.stdout, str) else (
                exc.stdout.decode("utf-8", errors="replace") if exc.stdout else ""
            )
            stderr = exc.stderr if isinstance(exc.stderr, str) else (
                exc.stderr.decode("utf-8", errors="replace") if exc.stderr else ""
            )
            return CliResult(
                args=cmd,
                returncode=-1,
                stdout=stdout,
                stderr=stderr,
                duration_ms=duration_ms,
                timed_out=True,
                terminated_cleanly=False,
            )

    def spawn(
        self,
        args: Sequence[str],
        cwd: Path | str | None = None,
        env: Mapping[str, str] | None = None,
        binary: Path | None = None,
    ) -> subprocess.Popen[str]:
        target_bin = binary or self.duino_bin
        if not target_bin.exists():
            raise FileNotFoundError(f"Executable not found at {target_bin}")
        cmd = [str(target_bin), *args]
        work_dir = str(cwd) if cwd is not None else str(self.sandbox.project_dir)
        run_env = dict(env) if env is not None else dict(self.sandbox.env)
        proc = subprocess.Popen(
            cmd,
            cwd=work_dir,
            env=run_env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            bufsize=1,
        )
        self._spawned_procs.append(proc)
        return proc

    def cleanup_spawned(self) -> None:
        for proc in self._spawned_procs:
            try:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=1.0)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait(timeout=1.0)
            except Exception:
                pass
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None:
                    try:
                        stream.close()
                    except Exception:
                        pass
        self._spawned_procs.clear()

    def spawn_monitor(
        self,
        extra_args: Sequence[str] = (),
        cwd: Path | str | None = None,
        env: Mapping[str, str] | None = None,
    ) -> subprocess.Popen[str]:
        return self.spawn(["monitor", *extra_args], cwd=cwd, env=env)

    def run_gui(
        self,
        args: Sequence[str] | None = None,
        cwd: Path | str | None = None,
        env: Mapping[str, str] | None = None,
        startup_wait_s: float = 1.2,
        terminate_timeout_s: float = 2.0,
    ) -> CliResult:
        if not self.duino_gui_bin.exists():
            raise FileNotFoundError(f"duino-gui binary not found at {self.duino_gui_bin}")

        cmd = [str(self.duino_gui_bin), *(args or ())]
        work_dir = str(cwd) if cwd is not None else str(self.sandbox.project_dir)
        run_env = dict(env) if env is not None else dict(self.sandbox.gui_env)

        start = time.monotonic()
        proc = subprocess.Popen(
            cmd,
            cwd=work_dir,
            env=run_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        try:
            stdout, stderr = proc.communicate(timeout=startup_wait_s)
            duration_ms = (time.monotonic() - start) * 1000.0
            return CliResult(
                args=cmd,
                returncode=proc.returncode,
                stdout=stdout,
                stderr=stderr,
                duration_ms=duration_ms,
                timed_out=False,
                terminated_cleanly=False,
            )
        except subprocess.TimeoutExpired:
            proc.terminate()
            killed = False
            try:
                stdout, stderr = proc.communicate(timeout=terminate_timeout_s)
            except subprocess.TimeoutExpired:
                proc.kill()
                killed = True
                stdout, stderr = proc.communicate()
            duration_ms = (time.monotonic() - start) * 1000.0
            return CliResult(
                args=cmd,
                returncode=proc.returncode if proc.returncode is not None else -15,
                stdout=stdout,
                stderr=stderr,
                duration_ms=duration_ms,
                timed_out=False,
                terminated_cleanly=not killed,
            )
