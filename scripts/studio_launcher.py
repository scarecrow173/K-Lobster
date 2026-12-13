# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "filelock>=3.16",
#   "psutil>=6.0",
# ]
# ///
"""Cross-platform Roblox Studio/Rojo launcher for this monorepo.

The launcher owns only processes it starts (plus explicitly adopted, unmanaged
Studio processes, which are never terminated).  Every mutation of session JSON
is protected by a lock file, and every session write is atomic.
"""

from __future__ import annotations

import argparse
import contextlib
import copy
import json
import os
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import psutil
from filelock import FileLock

DEFAULT_ROJO_PORT = 34872
DEFAULT_CAPTURE_PORT = 18765
STATE_DIR_NAME = ".studio-session"
ROJO_READY_TIMEOUT_SECONDS = 10.0
CAPTURE_READY_TIMEOUT_SECONDS = 15.0
STUDIO_SETTLE_SECONDS = 3.0
STUDIO_CLOSE_TIMEOUT_SECONDS = 8.0
SCHEMA_VERSION = 1


class LauncherError(Exception):
    """An actionable launcher failure in Reason/Expect/Fix form."""

    def __init__(self, reason: str, expect: str | None = None, fix: str | None = None):
        super().__init__(reason)
        self.reason = reason
        self.expect = expect
        self.fix = fix


def utc_now() -> str:
    # datetime.UTC is unavailable on Python 3.10, the lower bound in PEP 723.
    return datetime.now(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")  # noqa: UP017


def normalize_path_text(value: str | os.PathLike[str]) -> str:
    return os.path.normcase(os.path.normpath(str(value)))


def path_equal(left: str | os.PathLike[str], right: str | os.PathLike[str]) -> bool:
    return normalize_path_text(left) == normalize_path_text(right)


def printable_command(command: Iterable[str]) -> str:
    return shlex.join([str(part) for part in command])


def repo_relative(repo_root: Path, path: Path) -> str:
    try:
        return path.resolve().relative_to(repo_root.resolve()).as_posix()
    except ValueError:
        return str(path)


def error_text(exc: LauncherError) -> str:
    lines = [f"Reason: {exc.reason}"]
    if exc.expect:
        lines.append(f"Expect: {exc.expect}")
    if exc.fix:
        lines.append(f"Fix: {exc.fix}")
    return "\n".join(lines)


def validate_port(port: int, option: str = "--port") -> None:
    if not 1 <= port <= 65535:
        raise LauncherError(
            f"{option} value {port} is outside the TCP port range.",
            "Use an integer from 1 through 65535.",
            f"Retry with {option} 34872 or another free loopback port.",
        )


def configured_capture_port(cli_value: int | None) -> int:
    if cli_value is not None:
        return cli_value
    raw = os.environ.get("CAPTURE_BRIDGE_PORT")
    if raw in (None, ""):
        return DEFAULT_CAPTURE_PORT
    try:
        return int(raw)
    except ValueError as exc:
        raise LauncherError(
            f"CAPTURE_BRIDGE_PORT={raw!r} is not an integer.",
            "The capture bridge port must be an integer from 1 through 65535.",
            "Fix CAPTURE_BRIDGE_PORT or pass --capture-port explicitly.",
        ) from exc


@dataclass
class ProcessIdentity:
    pid: int
    exe: str | None
    cmdline: list[str]
    create_time: float
    name: str | None = None
    managed: bool = True

    def to_json(self) -> dict[str, Any]:
        return {
            "pid": self.pid,
            "exe": self.exe,
            "cmdline": self.cmdline,
            "create_time": self.create_time,
            "name": self.name,
            "managed": self.managed,
        }

    @classmethod
    def from_json(cls, data: Any) -> ProcessIdentity | None:
        if not isinstance(data, dict):
            return None
        try:
            pid = int(data["pid"])
            create_time = float(data["create_time"])
        except (KeyError, TypeError, ValueError):
            return None
        cmdline_raw = data.get("cmdline")
        cmdline = [str(part) for part in cmdline_raw] if isinstance(cmdline_raw, list) else []
        exe = data.get("exe")
        name = data.get("name")
        return cls(
            pid=pid,
            exe=str(exe) if exe else None,
            cmdline=cmdline,
            create_time=create_time,
            name=str(name) if name else None,
            managed=bool(data.get("managed", True)),
        )

    def unmanaged_copy(self) -> ProcessIdentity:
        return ProcessIdentity(
            pid=self.pid,
            exe=self.exe,
            cmdline=list(self.cmdline),
            create_time=self.create_time,
            name=self.name,
            managed=False,
        )


def identity_matches(current: ProcessIdentity, stored: ProcessIdentity, tolerance: float = 0.001) -> bool:
    if current.pid != stored.pid:
        return False
    if abs(current.create_time - stored.create_time) > tolerance:
        return False
    if stored.exe:
        if not current.exe:
            return False
        if normalize_path_text(current.exe) != normalize_path_text(stored.exe):
            return False
    if stored.cmdline and current.cmdline != stored.cmdline:
        return False
    return not (stored.cmdline and not current.cmdline)


def compact_process_text(identity: ProcessIdentity) -> str:
    return " ".join([identity.name or "", identity.exe or "", *identity.cmdline]).lower().replace(" ", "")


def role_matches(identity: ProcessIdentity, role: str) -> bool:
    text = compact_process_text(identity)
    primary_candidates = []
    if identity.exe:
        primary_candidates.append(Path(identity.exe).name.lower())
    if identity.name:
        primary_candidates.append(identity.name.lower())
    if identity.cmdline:
        primary_candidates.append(Path(identity.cmdline[0]).name.lower())
    primary = " ".join(primary_candidates)
    if role == "rojo":
        return "rojo" in primary
    if role == "studio":
        return "robloxstudio" in primary.replace(" ", "")
    if role == "obs_bridge":
        return "obs_capture_bridge" in text and "python" in primary
    if role == "obs_bridge_launcher":
        return "uv" in primary
    return True


class RealProcessController:
    """psutil-backed process controller used outside self-tests."""

    def cleanup_unverified_start(self, process: subprocess.Popen, role: str) -> str:
        if process.poll() is not None:
            return f"pid {process.pid} had already exited."
        if role == "studio":
            return f"Studio pid {process.pid} was not force-closed; verify it manually before retrying."

        errors: list[str] = []
        try:
            root = psutil.Process(process.pid)
            children = root.children(recursive=True)
        except psutil.Error:
            children = []
            errors.append(f"pid {process.pid} could not be inspected")

        for child in reversed(children):
            try:
                child.terminate()
            except psutil.Error:
                errors.append(f"descendant pid {child.pid} could not be terminated")
        try:
            process.terminate()
        except OSError:
            errors.append(f"pid {process.pid} could not be terminated")
        try:
            process.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            for child in reversed(children):
                try:
                    child.kill()
                except psutil.Error:
                    errors.append(f"descendant pid {child.pid} could not be killed")
            try:
                process.kill()
                process.wait(timeout=1.0)
            except (OSError, subprocess.TimeoutExpired):
                errors.append(f"pid {process.pid} could not be killed")

        if process.poll() is None or errors:
            detail = "; ".join(errors) if errors else "process did not exit"
            return f"unverified backend pid {process.pid} may still be running ({detail}); inspect and stop it manually."
        return f"freshly spawned backend pid {process.pid} and verified descendants were stopped."

    def start(self, command: list[str], cwd: Path, log_path: Path, role: str) -> ProcessIdentity:
        log_path.parent.mkdir(parents=True, exist_ok=True)
        kwargs: dict[str, Any] = {
            "cwd": str(cwd),
            "stdin": subprocess.DEVNULL,
            "stdout": None,
            "stderr": subprocess.STDOUT,
            "close_fds": os.name != "nt",
        }
        if os.name == "nt":
            kwargs["creationflags"] = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        else:
            kwargs["start_new_session"] = True
        try:
            with log_path.open("ab") as log:
                kwargs["stdout"] = log
                process = subprocess.Popen(command, **kwargs)
        except FileNotFoundError as exc:
            raise LauncherError(
                f"required executable {command[0]!r} was not found while starting {role}.",
                "Run the launcher through the repository toolchain so uv, rojo and mise are on PATH.",
                "Use mise exec -- uv run scripts/studio_launcher.py ... or the repository mise task.",
            ) from exc
        except OSError as exc:
            raise LauncherError(
                f"could not start {role}: {exc}",
                "The executable must be runnable and the log path must be writable.",
                "Inspect the command and log path, then retry.",
            ) from exc

        deadline = time.monotonic() + 2.0
        identity: ProcessIdentity | None = None
        while time.monotonic() < deadline:
            identity = self.identity(process.pid)
            if identity is not None and role_matches(identity, role):
                return identity
            if process.poll() is not None:
                break
            time.sleep(0.02)
        cleanup_note = self.cleanup_unverified_start(process, role)
        raise LauncherError(
            f"{role} process {process.pid} exited or did not expose its expected executable identity within 2s. {cleanup_note}",
            "A managed process must stay alive long enough to record PID, exact creation time, executable and command line.",
            f"Inspect {log_path} for the process startup error.",
        )

    def identity(self, pid: int) -> ProcessIdentity | None:
        if pid <= 0:
            return None
        try:
            process = psutil.Process(pid)
            if not process.is_running():
                return None
            create_time = float(process.create_time())
            try:
                exe = process.exe() or None
            except (psutil.Error, OSError):
                exe = None
            try:
                cmdline = [str(part) for part in process.cmdline()]
            except (psutil.Error, OSError):
                cmdline = []
            try:
                name = process.name()
            except (psutil.Error, OSError):
                name = None
            return ProcessIdentity(pid=pid, exe=exe, cmdline=cmdline, create_time=create_time, name=name)
        except (psutil.Error, OSError):
            return None

    def same(self, stored: ProcessIdentity) -> bool:
        current = self.identity(stored.pid)
        return current is not None and identity_matches(current, stored)

    def is_live(self, stored: ProcessIdentity | None, role: str | None = None) -> bool:
        if stored is None or not self.same(stored):
            return False
        return not (role and not role_matches(stored, role))

    def terminate(self, stored: ProcessIdentity, force_after: float = 4.0) -> str:
        if not self.same(stored):
            return "stale"
        try:
            process = psutil.Process(stored.pid)
        except psutil.NoSuchProcess:
            return "stale"
        try:
            process.terminate()
        except psutil.NoSuchProcess:
            return "stopped"
        except psutil.Error:
            return "failed"
        try:
            process.wait(timeout=max(0.1, force_after))
            return "stopped"
        except psutil.TimeoutExpired:
            if not self.same(stored):
                return "stopped"
            try:
                process.kill()
                process.wait(timeout=2.0)
                return "stopped"
            except psutil.Error:
                return "failed"
        except psutil.Error:
            return "failed"

    def descendants(self, root: ProcessIdentity) -> list[ProcessIdentity]:
        if not self.same(root):
            return []
        try:
            children = psutil.Process(root.pid).children(recursive=True)
        except psutil.Error:
            return []
        result: list[ProcessIdentity] = []
        for child in children:
            identity = self.identity(child.pid)
            if identity is not None:
                result.append(identity)
        return result

    def wait_gone(self, stored: ProcessIdentity, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if not self.same(stored):
                return True
            time.sleep(0.1)
        return not self.same(stored)

    def tcp_open(self, port: int, host: str = "127.0.0.1") -> bool:
        try:
            with socket.create_connection((host, port), timeout=0.25):
                return True
        except OSError:
            return False

    def wait_tcp(self, port: int, timeout: float, process: ProcessIdentity | None = None) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if process is not None and not self.same(process):
                raise TimeoutError(f"process {process.pid} exited before port {port} became ready")
            if self.tcp_open(port):
                return
            time.sleep(0.1)
        raise TimeoutError(f"port {port} did not accept TCP connections within {timeout:.1f}s")

    @staticmethod
    def _listening_loopback(connection: Any, port: int) -> bool:
        local = connection.laddr
        if not local or int(local.port) != port:
            return False
        if connection.status != psutil.CONN_LISTEN:
            return False
        return local.ip in {"127.0.0.1", "0.0.0.0", "::1", "::", "localhost"}

    def port_owner(self, port: int) -> int | None:
        saw_listener = False
        try:
            connections = psutil.net_connections(kind="tcp")
        except (psutil.Error, PermissionError, OSError):
            connections = []
        for connection in connections:
            if not self._listening_loopback(connection, port):
                continue
            saw_listener = True
            if connection.pid is not None:
                return int(connection.pid)

        if sys.platform == "darwin":
            for process in psutil.process_iter():
                try:
                    process_connections = process.net_connections(kind="tcp")
                except (psutil.Error, PermissionError, OSError):
                    continue
                if any(self._listening_loopback(connection, port) for connection in process_connections):
                    return int(process.pid)

        if saw_listener or self.tcp_open(port):
            return -1
        return None

    def iter_processes(self) -> list[ProcessIdentity]:
        result: list[ProcessIdentity] = []
        for process in psutil.process_iter():
            identity = self.identity(process.pid)
            if identity is not None:
                result.append(identity)
        return result

    def get_json(self, url: str, timeout: float = 1.0) -> dict[str, Any]:
        request = urllib.request.Request(url, method="GET")
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                payload = json.loads(response.read().decode("utf-8"))
        except (OSError, urllib.error.URLError, json.JSONDecodeError) as exc:
            raise TimeoutError(f"GET {url} failed: {exc}") from exc
        if not isinstance(payload, dict):
            raise TimeoutError(f"GET {url} did not return a JSON object")
        return payload

    def request_studio_close(self, stored: ProcessIdentity) -> str:
        if not self.is_live(stored, "studio"):
            return "stale"
        if sys.platform.startswith("win"):
            return self._windows_wm_close(stored.pid)
        if sys.platform == "darwin":
            return self._macos_clean_close(stored.pid)
        return "unsupported"

    @staticmethod
    def _windows_wm_close(pid: int) -> str:
        try:
            import ctypes
            from ctypes import wintypes
        except ImportError:
            return "unsupported"
        user32 = ctypes.windll.user32
        enum_proc_type = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
        handles: list[int] = []

        def callback(hwnd: int, _lparam: int) -> bool:
            window_pid = wintypes.DWORD()
            user32.GetWindowThreadProcessId(hwnd, ctypes.byref(window_pid))
            if int(window_pid.value) == pid and user32.IsWindowVisible(hwnd):
                handles.append(hwnd)
            return True

        callback_ref = enum_proc_type(callback)
        if not user32.EnumWindows(callback_ref, 0):
            return "failed"
        if not handles:
            return "no-window"
        wm_close = 0x0010
        posted = 0
        for hwnd in handles:
            if user32.PostMessageW(hwnd, wm_close, 0, 0):
                posted += 1
        return "requested" if posted else "failed"

    @staticmethod
    def _macos_clean_close(pid: int) -> str:
        script = (
            'tell application "System Events" to tell (first application process whose unix id is '
            f"{pid}) to keystroke \"q\" using command down"
        )
        try:
            result = subprocess.run(
                ["osascript", "-e", script],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return "failed"
        return "requested" if result.returncode == 0 else "failed"


@dataclass
class StudioDiscovery:
    path: Path | None
    source: str
    candidates: list[Path] = field(default_factory=list)


def _platform_key(value: str | None = None) -> str:
    raw = (value or sys.platform).lower()
    if raw.startswith("win") or raw == "windows":
        return "windows"
    if raw in {"darwin", "macos", "mac"}:
        return "macos"
    return raw


def discover_studio(
    platform_name: str | None = None,
    env: dict[str, str] | None = None,
    mac_roots: list[Path] | None = None,
) -> StudioDiscovery:
    """Find Roblox Studio without hard-coding a versioned install folder."""

    env_map = dict(os.environ if env is None else env)
    os_key = _platform_key(platform_name)
    candidates: list[Path] = []

    override = env_map.get("ROBLOX_STUDIO_PATH")
    if override:
        override_path = Path(override).expanduser()
        candidates.append(override_path)
        if override_path.is_file():
            return StudioDiscovery(override_path, "ROBLOX_STUDIO_PATH", candidates)
        return StudioDiscovery(None, "ROBLOX_STUDIO_PATH invalid", candidates)

    if os_key == "windows":
        local_appdata = Path(env_map.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        version_roots = [local_appdata / "Roblox" / "Versions"]
        for variable in ("ProgramFiles", "ProgramFiles(x86)"):
            program_files = env_map.get(variable)
            if program_files:
                version_roots.append(Path(program_files) / "Roblox" / "Versions")
                candidates.append(Path(program_files) / "RobloxStudioBeta.exe")
        executables: list[Path] = []
        for root in version_roots:
            if not root.is_dir():
                continue
            for version_dir in root.glob("version-*"):
                exe = version_dir / "RobloxStudioBeta.exe"
                candidates.append(exe)
                if exe.is_file():
                    executables.append(exe)
        for direct in candidates:
            if direct.name == "RobloxStudioBeta.exe" and direct.is_file():
                executables.append(direct)
        if executables:
            newest = max(executables, key=lambda path: (path.stat().st_mtime_ns, str(path)))
            return StudioDiscovery(newest, "windows-version-scan", candidates)
        if os.name == "nt":
            registry_path = _studio_from_windows_registry()
            if registry_path:
                candidates.append(registry_path)
                return StudioDiscovery(registry_path, "windows-registry", candidates)
        return StudioDiscovery(None, "windows-not-found", candidates)

    if os_key == "macos":
        roots = mac_roots or [Path("/Applications"), Path.home() / "Applications"]
        for root in roots:
            exe = root / "RobloxStudio.app" / "Contents" / "MacOS" / "RobloxStudio"
            candidates.append(exe)
            if exe.is_file():
                return StudioDiscovery(exe, "macos-applications", candidates)
        return StudioDiscovery(None, "macos-not-found", candidates)

    return StudioDiscovery(None, f"unsupported-platform:{os_key}", candidates)


def _studio_from_windows_registry() -> Path | None:
    if os.name != "nt":
        return None
    try:
        import winreg
    except ImportError:
        return None
    keys = [
        (winreg.HKEY_CLASSES_ROOT, r"roblox-studio\shell\open\command"),
        (winreg.HKEY_CURRENT_USER, r"Software\Classes\roblox-studio\shell\open\command"),
    ]
    for root, subkey in keys:
        try:
            with winreg.OpenKey(root, subkey) as key:
                value, _ = winreg.QueryValueEx(key, "")
        except OSError:
            continue
        if not isinstance(value, str):
            continue
        first = value.strip().split('"')[1] if value.strip().startswith('"') and '"' in value.strip()[1:] else value.split()[0]
        candidate = Path(first)
        if candidate.name.lower() == "robloxstudiobeta.exe" and candidate.is_file():
            return candidate
    return None


class StateStore:
    def __init__(self, repo_root: Path):
        self.repo_root = repo_root
        self.state_dir = repo_root / STATE_DIR_NAME
        self.lock_path = self.state_dir / "launcher.lock"

    @contextlib.contextmanager
    def locked(self):
        self.state_dir.mkdir(parents=True, exist_ok=True)
        with FileLock(str(self.lock_path)):
            yield

    def session_path(self, project: str) -> Path:
        return self.state_dir / f"{project}.json"

    def load(self, project: str) -> dict[str, Any] | None:
        path = self.session_path(project)
        if not path.is_file():
            return None
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return {"project": project, "invalid": True, "processes": {}}
        if not isinstance(data, dict):
            return {"project": project, "invalid": True, "processes": {}}
        data.setdefault("project", project)
        data.setdefault("processes", {})
        return data

    def load_all(self) -> dict[str, dict[str, Any]]:
        if not self.state_dir.is_dir():
            return {}
        result: dict[str, dict[str, Any]] = {}
        for path in sorted(self.state_dir.glob("*.json")):
            data = self.load(path.stem)
            if data is not None:
                result[path.stem] = data
        return result

    def save(self, project: str, data: dict[str, Any]) -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)
        data = dict(data)
        data["updated_at"] = utc_now()
        path = self.session_path(project)
        fd, temp_name = tempfile.mkstemp(prefix=f".{project}.", suffix=".tmp", dir=self.state_dir)
        try:
            with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
                json.dump(data, handle, indent=2, sort_keys=True)
                handle.write("\n")
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temp_name, path)
        except Exception:
            with contextlib.suppress(OSError):
                os.unlink(temp_name)
            raise

    def remove(self, project: str) -> None:
        with contextlib.suppress(FileNotFoundError):
            self.session_path(project).unlink()


def discover_projects(repo_root: Path) -> list[str]:
    games = repo_root / "games"
    if not games.is_dir():
        return []
    return sorted(path.parent.name for path in games.glob("*/default.project.json") if path.is_file())


def require_project(repo_root: Path, project: str | None) -> Path:
    projects = discover_projects(repo_root)
    available = ", ".join(projects) if projects else "(none)"
    if not project:
        raise LauncherError(
            "no project was specified.",
            f"Choose a games/ directory containing default.project.json. Available: {available}.",
            "Run uv run scripts/studio_launcher.py up <project>.",
        )
    project_file = repo_root / "games" / project / "default.project.json"
    if project not in projects or not project_file.is_file():
        raise LauncherError(
            f"project {project!r} does not have games/{project}/default.project.json.",
            f"Choose one of the valid projects: {available}.",
            "Run uv run scripts/studio_launcher.py status to list projects, then retry with an exact project name.",
        )
    return project_file


def process_from(data: dict[str, Any], role: str) -> ProcessIdentity | None:
    processes = data.get("processes")
    if not isinstance(processes, dict):
        return None
    return ProcessIdentity.from_json(processes.get(role))


def put_process(data: dict[str, Any], role: str, identity: ProcessIdentity) -> None:
    processes = data.setdefault("processes", {})
    processes[role] = identity.to_json()


def remove_process(data: dict[str, Any], *roles: str) -> None:
    processes = data.setdefault("processes", {})
    for role in roles:
        processes.pop(role, None)


def new_session(project: str, port: int, capture_port: int, rbxl_path: Path) -> dict[str, Any]:
    now = utc_now()
    return {
        "schema_version": SCHEMA_VERSION,
        "project": project,
        "port": port,
        "capture_port": capture_port,
        "rbxl_path": str(rbxl_path),
        "rojo_pid": None,
        "studio_pid": None,
        "obs_bridge_pid": None,
        "obs_bridge_launcher_pid": None,
        "started_at": now,
        "created_at": now,
        "updated_at": now,
        "logs": {},
        "processes": {},
    }


def refresh_top_level(data: dict[str, Any]) -> None:
    processes = data.setdefault("processes", {})
    for role, key in (
        ("rojo", "rojo_pid"),
        ("studio", "studio_pid"),
        ("obs_bridge", "obs_bridge_pid"),
        ("obs_bridge_launcher", "obs_bridge_launcher_pid"),
    ):
        identity = ProcessIdentity.from_json(processes.get(role))
        data[key] = identity.pid if identity else None


def missing_project_paths(project_file: Path) -> list[Path]:
    """Find missing Rojo inputs, including nested project dependencies and Blink outputs."""

    missing: list[Path] = []
    visited_projects: set[str] = set()

    def scan_project(path: Path) -> None:
        project_key = normalize_path_text(path)
        if project_key in visited_projects:
            return
        visited_projects.add(project_key)
        try:
            document = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return

        def walk(node: Any, base: Path) -> None:
            if isinstance(node, dict):
                raw_path = node.get("$path")
                if isinstance(raw_path, str):
                    candidate = (base / raw_path).resolve()
                    if not candidate.exists():
                        missing.append(candidate)
                    elif candidate.is_file() and candidate.name.endswith(".project.json"):
                        scan_project(candidate)
                for value in node.values():
                    walk(value, base)
            elif isinstance(node, list):
                for value in node:
                    walk(value, base)

        walk(document, path.parent)

    scan_project(project_file.resolve())

    # A Wally manifest means the dependency directory is required even when a
    # project file does not mount it directly (for example during a partial or
    # freshly generated project edit).
    if (project_file.parent / "wally.toml").is_file() and not (project_file.parent / "Packages").is_dir():
        missing.append((project_file.parent / "Packages").resolve())

    # Blink schemas declare generated Luau outputs.  Those outputs live below a
    # directory that Rojo can still mount when empty, so a plain $path existence
    # check is not enough for a fresh checkout.
    network_dir = project_file.parent / "network"
    if network_dir.is_dir():
        output_re = re.compile(r"(?m)^\s*option\s+\w*Output\s*=\s*\"([^\"]+)\"")
        for schema in sorted(network_dir.glob("*.blink")):
            try:
                text = schema.read_text(encoding="utf-8")
            except OSError:
                continue
            for output in output_re.findall(text):
                candidate = (schema.parent / output).resolve()
                if not candidate.is_file():
                    missing.append(candidate)

    unique: list[Path] = []
    seen: set[str] = set()
    for path in missing:
        key = normalize_path_text(path)
        if key not in seen:
            seen.add(key)
            unique.append(path)
    return unique


def parse_lock_text(text: str) -> int | None:
    lines = [line.strip() for line in text.replace("\r", "\n").split("\n") if line.strip()]
    if not lines:
        return None
    if "|" in lines[0]:
        fields = [field.strip() for field in lines[0].split("|") if field.strip()]
    else:
        fields = lines[:4]
    for field_value in fields:
        if field_value.isdigit():
            return int(field_value)
    return None


def studio_autosaves_dirs(env: dict[str, str] | None = None) -> list[Path]:
    env_map = dict(os.environ if env is None else env)
    override = env_map.get("ROBLOX_STUDIO_AUTOSAVES")
    if override:
        return [Path(override).expanduser()]
    if sys.platform.startswith("win"):
        local = Path(env_map.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        return [local / "Roblox" / "RobloxStudio" / "AutoSaves"]
    if sys.platform == "darwin":
        return [
            Path.home() / "Library" / "Application Support" / "Roblox" / "RobloxStudio" / "AutoSaves",
            Path.home() / "Library" / "Application Support" / "RobloxStudio" / "AutoSaves",
        ]
    return []


def lock_candidates(rbxl_path: Path) -> list[Path]:
    paths = [Path(str(rbxl_path) + ".lock")]
    for directory in studio_autosaves_dirs():
        paths.append(directory / f"{rbxl_path.name}.lock")
    unique: list[Path] = []
    seen: set[str] = set()
    for path in paths:
        key = normalize_path_text(path)
        if key not in seen:
            seen.add(key)
            unique.append(path)
    return unique


@dataclass
class LockInspection:
    path: Path
    pid: int | None
    parseable: bool
    live_studio: bool
    stale: bool


def inspect_place_locks(rbxl_path: Path, controller: Any) -> list[LockInspection]:
    inspections: list[LockInspection] = []
    for path in lock_candidates(rbxl_path):
        if not path.is_file():
            continue
        try:
            pid = parse_lock_text(path.read_text(encoding="utf-8", errors="ignore"))
        except OSError:
            pid = None
        identity = controller.identity(pid) if pid else None
        live_studio = identity is not None and role_matches(identity, "studio")
        inspections.append(
            LockInspection(
                path=path,
                pid=pid,
                parseable=pid is not None,
                live_studio=live_studio,
                stale=pid is not None and not live_studio,
            )
        )
    return inspections


def find_unowned_studio_candidates(
    rbxl_path: Path,
    controller: Any,
    excluded_pids: set[int] | None = None,
) -> list[tuple[ProcessIdentity, str]]:
    excluded = excluded_pids or set()
    candidates: dict[int, tuple[ProcessIdentity, str]] = {}

    for identity in controller.iter_processes():
        if identity.pid in excluded or not role_matches(identity, "studio"):
            continue
        for argument in identity.cmdline[1:]:
            if path_equal(argument, rbxl_path):
                candidates[identity.pid] = (identity.unmanaged_copy(), "command-line")
                break

    for inspection in inspect_place_locks(rbxl_path, controller):
        if not inspection.live_studio or inspection.pid in excluded or inspection.pid in candidates:
            continue
        identity = controller.identity(inspection.pid)
        if identity is not None:
            candidates[identity.pid] = (identity.unmanaged_copy(), str(inspection.path))

    return list(candidates.values())


@dataclass
class DownReport:
    project: str
    studio_left: list[int] = field(default_factory=list)
    stale_only: bool = False
    missing: bool = False


Runner = Callable[[list[str], Path], None]
Output = Callable[[str], None]


def default_runner(command: list[str], cwd: Path) -> None:
    print(f"+ {printable_command(command)}")
    try:
        result = subprocess.run(command, cwd=str(cwd), check=False)
    except FileNotFoundError as exc:
        raise LauncherError(
            f"required executable {command[0]!r} was not found.",
            "The repository toolchain must provide mise and rojo.",
            "Run mise install, then retry through mise exec -- uv run scripts/studio_launcher.py.",
        ) from exc
    if result.returncode != 0:
        raise LauncherError(
            f"command failed with exit code {result.returncode}: {printable_command(command)}",
            "The build or setup step must complete before Studio is launched.",
            "Fix the command output above, then retry studio_launcher up.",
        )


class StudioLauncher:
    def __init__(
        self,
        repo_root: Path,
        controller: Any | None = None,
        runner: Runner | None = None,
        out: Output = print,
        sleep: Callable[[float], None] = time.sleep,
        studio_discovery: Callable[[], StudioDiscovery] | None = None,
    ):
        self.repo_root = repo_root.resolve()
        self.controller = controller or RealProcessController()
        self.runner = runner or default_runner
        self.out = out
        self.sleep = sleep
        self.discover_studio = studio_discovery or discover_studio
        self.store = StateStore(self.repo_root)

    def live_role(self, data: dict[str, Any] | None, role: str) -> ProcessIdentity | None:
        if not data:
            return None
        identity = process_from(data, role)
        return identity if identity and self.controller.is_live(identity, role) else None

    def identity_tree_matches(self, root: ProcessIdentity, owner_pid: int) -> bool:
        if owner_pid == root.pid and self.controller.same(root):
            return True
        return any(child.pid == owner_pid and self.controller.same(child) for child in self.controller.descendants(root))

    def rojo_owner_status(self, port: int, rojo: ProcessIdentity) -> tuple[bool, str]:
        owner_pid = self.controller.port_owner(port)
        if owner_pid is None:
            return False, f"127.0.0.1:{port} has no TCP listener"
        if owner_pid < 0:
            return True, "port owner pid is not observable"
        if self.identity_tree_matches(rojo, owner_pid):
            return True, f"port owner pid {owner_pid} is the managed rojo process tree"
        return False, f"127.0.0.1:{port} is owned by pid {owner_pid}, outside managed rojo pid {rojo.pid} and its verified descendants"

    def rojo_ready(self, port: int, rojo: ProcessIdentity) -> tuple[bool, str]:
        if not self.controller.is_live(rojo, "rojo"):
            return False, f"recorded rojo pid {rojo.pid} is not live"
        if not self.controller.tcp_open(port):
            return False, f"127.0.0.1:{port} is not accepting TCP connections"
        return self.rojo_owner_status(port, rojo)

    def require_rojo_ready(self, port: int, rojo: ProcessIdentity, timeout: float) -> None:
        self.controller.wait_tcp(port, timeout, rojo)
        ready, reason = self.rojo_ready(port, rojo)
        if not ready:
            raise LauncherError(
                f"rojo readiness rejected: {reason}.",
                "The TCP listener on the Rojo port must belong to the recorded managed rojo process or a verified descendant whenever the owner pid is observable.",
                "Stop the conflicting process or choose another --port; confirm the Rojo plugin connection separately before pressing Play.",
            )

    @staticmethod
    def inferred_role(identity: ProcessIdentity) -> str | None:
        for role in ("obs_bridge", "obs_bridge_launcher", "rojo", "studio"):
            if role_matches(identity, role):
                return role
        return None

    def stop_identity(self, identity: ProcessIdentity, role: str | None) -> None:
        if not identity.managed or not self.controller.is_live(identity, role):
            return
        result = self.controller.terminate(identity)
        if result == "failed" or self.controller.same(identity):
            label = role or "process"
            raise LauncherError(
                f"failed to stop managed {label} pid {identity.pid}.",
                "Managed backend processes must exit before launcher state is removed.",
                "Inspect the process and retry down; the session JSON was left in place.",
            )

    def session_has_live_process(self, data: dict[str, Any]) -> bool:
        processes = data.get("processes")
        if not isinstance(processes, dict):
            return False
        for role in processes:
            if self.live_role(data, role):
                return True
        return False

    def cleanup_stale_sessions_locked(self) -> list[str]:
        removed: list[str] = []
        for project, data in self.store.load_all().items():
            if data.get("invalid"):
                self.store.remove(project)
                removed.append(project)
                continue
            if not self.session_has_live_process(data):
                self.store.remove(project)
                removed.append(project)
        return removed

    def capture_health(self, port: int) -> dict[str, Any]:
        return self.controller.get_json(f"http://127.0.0.1:{port}/health", timeout=1.0)

    def capture_owner_is_managed(self, data: dict[str, Any] | None, owner_pid: int | None) -> bool:
        if data is None or owner_pid is None:
            return False
        for role in ("obs_bridge", "obs_bridge_launcher"):
            identity = process_from(data, role)
            if identity is not None and identity.pid == owner_pid and self.controller.same(identity):
                return True
        launcher = process_from(data, "obs_bridge_launcher")
        if launcher is not None and self.controller.same(launcher):
            return any(child.pid == owner_pid for child in self.controller.descendants(launcher))
        return False

    def capture_health_acceptable(self, payload: dict[str, Any]) -> tuple[bool, str]:
        if payload.get("dryRun") is True:
            return False, "capture bridge is running in dry-run mode"
        if payload.get("ok") is not True:
            return False, "capture bridge health did not report ok=true"
        if payload.get("connected") is not True:
            return False, "capture bridge is not connected to OBS"
        return True, "healthy"

    def wait_capture_health(self, port: int, timeout: float = CAPTURE_READY_TIMEOUT_SECONDS) -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        last_error = "no response"
        while time.monotonic() < deadline:
            try:
                payload = self.capture_health(port)
                acceptable, reason = self.capture_health_acceptable(payload)
                if payload.get("dryRun") is True:
                    raise LauncherError(
                        "the capture bridge /health endpoint reported dryRun=true.",
                        "studio_launcher must never reuse or start a mocked capture bridge for real capture automation.",
                        "Stop the dry-run bridge and retry with --with-capture against a real OBS WebSocket.",
                    )
                if acceptable:
                    return payload
                last_error = reason
            except LauncherError:
                raise
            except (TimeoutError, OSError, json.JSONDecodeError) as exc:
                last_error = str(exc)
            self.sleep(0.2)
        raise LauncherError(
            f"capture bridge on 127.0.0.1:{port} did not become healthy: {last_error}.",
            "The bridge must return /health with ok=true, connected=true and dryRun=false.",
            "Start OBS with WebSocket enabled, verify CAPTURE_BRIDGE_PORT/OBS_WS_* settings, then retry.",
        )

    def stop_tree(self, root: ProcessIdentity | None, known_children: list[ProcessIdentity] | None = None) -> None:
        children: list[ProcessIdentity] = []
        if root is not None:
            children.extend(self.controller.descendants(root))
        children.extend(known_children or [])
        unique: dict[int, ProcessIdentity] = {child.pid: child for child in children}
        for child in sorted(unique.values(), key=lambda item: item.create_time, reverse=True):
            self.stop_identity(child, self.inferred_role(child))
        if root is not None:
            self.stop_identity(root, self.inferred_role(root))

    def stop_capture(self, data: dict[str, Any]) -> None:
        bridge = process_from(data, "obs_bridge")
        launcher = process_from(data, "obs_bridge_launcher")
        if launcher is not None:
            self.stop_tree(launcher, [bridge] if bridge else [])
        elif bridge is not None:
            self.stop_identity(bridge, "obs_bridge")
        remove_process(data, "obs_bridge", "obs_bridge_launcher")

    def stop_rojo(self, data: dict[str, Any]) -> None:
        rojo = process_from(data, "rojo")
        if rojo is not None:
            self.stop_identity(rojo, "rojo")
        remove_process(data, "rojo")

    def stop_studio_gracefully(self, data: dict[str, Any], keep_studio: bool) -> list[int]:
        studio = process_from(data, "studio")
        if studio is None:
            return []
        live = self.live_role(data, "studio")
        if live is None:
            remove_process(data, "studio")
            return []
        if keep_studio or not studio.managed:
            self.out(f"Studio pid {studio.pid} left running ({'requested' if keep_studio else 'unmanaged/adopted'}).")
            return [studio.pid]
        result = self.controller.request_studio_close(studio)
        if result == "requested":
            if self.controller.wait_gone(studio, STUDIO_CLOSE_TIMEOUT_SECONDS):
                self.out(f"Studio pid {studio.pid} closed gracefully.")
                return []
            self.out(f"warning: Studio pid {studio.pid} did not exit after a graceful close request; leaving it running.")
            return [studio.pid]
        if result == "stale":
            return []
        self.out(f"warning: graceful Studio close is unavailable here ({result}); leaving pid {studio.pid} running.")
        return [studio.pid]

    def down_locked(self, project: str, keep_studio: bool = False, require_studio_closed: bool = False) -> DownReport:
        data = self.store.load(project)
        if data is None:
            return DownReport(project=project, missing=True)
        if data.get("invalid"):
            self.store.remove(project)
            return DownReport(project=project, stale_only=True)

        if not self.session_has_live_process(data):
            self.store.remove(project)
            self.out(f"{project}: removed stale session state (no recorded live process identities).")
            return DownReport(project=project, stale_only=True)

        studio_left = self.stop_studio_gracefully(data, keep_studio)
        if studio_left and require_studio_closed:
            self.out(f"{project}: Studio still running; backend processes left untouched so the existing session remains coherent.")
            return DownReport(project=project, studio_left=studio_left)
        self.stop_capture(data)
        self.stop_rojo(data)
        self.store.remove(project)
        self.out(f"{project}: launcher session stopped; state file removed.")
        return DownReport(project=project, studio_left=studio_left)

    def conflict_projects_locked(self, port: int, capture_port: int, project: str, with_capture: bool) -> set[str]:
        conflicts: set[str] = set()
        for other_project, data in self.store.load_all().items():
            if other_project == project or not self.session_has_live_process(data):
                continue
            if int(data.get("port") or -1) == port:
                conflicts.add(other_project)
                continue
            if with_capture and int(data.get("capture_port") or -1) == capture_port and self.live_role(data, "obs_bridge"):
                conflicts.add(other_project)
        return conflicts

    def managed_pids_locked(self) -> set[int]:
        pids: set[int] = set()
        for data in self.store.load_all().values():
            processes = data.get("processes")
            if not isinstance(processes, dict):
                continue
            for raw in processes.values():
                identity = ProcessIdentity.from_json(raw)
                if identity and identity.managed:
                    pids.add(identity.pid)
        return pids

    def is_idempotent(self, data: dict[str, Any] | None, port: int, with_capture: bool, capture_port: int) -> bool:
        if not data or int(data.get("port") or -1) != port:
            return False
        rojo = self.live_role(data, "rojo")
        if rojo is None or self.live_role(data, "studio") is None:
            return False
        ready, _reason = self.rojo_ready(port, rojo)
        if not ready:
            return False
        if not with_capture:
            return True
        if int(data.get("capture_port") or -1) != capture_port or self.live_role(data, "obs_bridge") is None:
            return False
        try:
            acceptable, _ = self.capture_health_acceptable(self.capture_health(capture_port))
            return acceptable
        except (TimeoutError, OSError, json.JSONDecodeError):
            return False

    def build_place(self, project: str, project_file: Path, rbxl_path: Path) -> None:
        rbxl_path.parent.mkdir(parents=True, exist_ok=True)

        for inspection in inspect_place_locks(rbxl_path, self.controller):
            if inspection.live_studio:
                raise LauncherError(
                    f"{rbxl_path.name} is already open in Studio pid {inspection.pid}.",
                    "The launcher must not overwrite a place file while Studio owns its lock.",
                    "Reuse the open Studio instance or close it, then retry.",
                )
            if not inspection.parseable:
                raise LauncherError(
                    f"cannot identify the owner of lock file {inspection.path}.",
                    "A .rbxl.lock must resolve to a live Roblox Studio PID before the place can be rebuilt safely.",
                    "Close Studio if it is open. If no Studio process owns the file, remove the stale lock and retry.",
                )
        missing = missing_project_paths(project_file)
        project_arg = repo_relative(self.repo_root, project_file)
        rbxl_arg = repo_relative(self.repo_root, rbxl_path)
        if missing:
            shown = ", ".join(str(path) for path in missing[:4])
            self.out(f"Missing dependency/generated inputs detected ({shown}); running repository setup first.")
            self.runner(["mise", "run", "build", project], self.repo_root)
        else:
            self.runner(["rojo", "build", project_arg, "-o", rbxl_arg], self.repo_root)
        if not rbxl_path.is_file():
            raise LauncherError(
                f"the build step completed without creating {rbxl_path}.",
                "The setup or rojo build step must produce the exact place file passed to Studio.",
                "Inspect the rojo build output and project file paths, then retry.",
            )

    def conflict_owns_rojo_pid(self, conflicts: set[str], owner_pid: int) -> bool:
        for owner in conflicts:
            data = self.store.load(owner)
            rojo = self.live_role(data, "rojo") if data else None
            if rojo is not None and self.identity_tree_matches(rojo, owner_pid):
                return True
        return False

    def conflict_owns_capture_pid(self, conflicts: set[str], owner_pid: int) -> bool:
        for owner in conflicts:
            if self.capture_owner_is_managed(self.store.load(owner), owner_pid):
                return True
        return False

    def external_port_error(self, port: int, owner_pid: int) -> LauncherError:
        return LauncherError(
            f"127.0.0.1:{port} is already owned by an unmanaged process (pid {owner_pid if owner_pid >= 0 else 'unknown'}).",
            "The launcher may replace only port owners recorded in its own session state with explicit --switch consent.",
            "Close the external process, choose another --port, or run status/down for the owning launcher session.",
        )

    def up(
        self,
        project_name: str | None,
        port: int = DEFAULT_ROJO_PORT,
        capture_port: int = DEFAULT_CAPTURE_PORT,
        with_capture: bool = False,
        no_build: bool = False,
        switch: bool = False,
        dry_run: bool = False,
    ) -> int:
        validate_port(port)
        validate_port(capture_port, "--capture-port")
        project_file = require_project(self.repo_root, project_name)
        project = project_file.parent.name
        rbxl_path = (self.repo_root / "build" / f"{project}.rbxl").resolve()
        if dry_run:
            return self.dry_up(project, project_file, rbxl_path, port, capture_port, with_capture, no_build, switch)

        with self.store.locked():
            removed = self.cleanup_stale_sessions_locked()
            for stale_project in removed:
                self.out(f"{stale_project}: cleaned stale session state.")

            data = self.store.load(project)
            if self.is_idempotent(data, port, with_capture, capture_port):
                refresh_top_level(data or {})
                self.out(f"{project}: already running (rojo port {port}, studio pid {(data or {}).get('studio_pid')}); no duplicate started.")
                self.print_session_summary(data or {})
                return 0

            conflicts = self.conflict_projects_locked(port, capture_port, project, with_capture)
            if conflicts and not switch:
                owners = ", ".join(sorted(conflicts))
                raise LauncherError(
                    f"requested port configuration is already owned by managed session(s): {owners}.",
                    "Changing the owner of a Rojo or capture port requires explicit consent because the wrong Studio could otherwise sync.",
                    f"Retry with --switch to stop {owners} first, or choose a different --port/--capture-port for parallel sessions.",
                )
            rojo_existing = self.live_role(data, "rojo") if data else None
            owner_pid = self.controller.port_owner(port)
            if owner_pid is not None and owner_pid >= 0:
                matches_existing = rojo_existing is not None and self.identity_tree_matches(rojo_existing, owner_pid)
                allowed_switch_owner = switch and self.conflict_owns_rojo_pid(conflicts, owner_pid)
                if not matches_existing and not allowed_switch_owner:
                    raise self.external_port_error(port, owner_pid)

            if with_capture:
                capture_owner = self.controller.port_owner(capture_port)
                if capture_owner is not None and capture_owner >= 0:
                    allowed_switch_capture = switch and self.conflict_owns_capture_pid(conflicts, capture_owner)
                    if not self.capture_owner_is_managed(data, capture_owner) and not allowed_switch_capture:
                        raise LauncherError(
                            f"capture port 127.0.0.1:{capture_port} is owned by an unmanaged process.",
                            "The capture bridge is loopback automation and must not be hijacked or reused blindly.",
                            "Close that process or retry with --capture-port <free-port>.",
                        )

            preexisting_data = copy.deepcopy(data) if data is not None else None
            if data is None:
                data = new_session(project, port, capture_port, rbxl_path)
            original_port = int(data.get("port") or port)
            data["port"] = port
            data["capture_port"] = capture_port
            data["rbxl_path"] = str(rbxl_path)
            logs = data.setdefault("logs", {})
            logs.setdefault("rojo", str(self.store.state_dir / f"{project}_rojo.log"))
            logs.setdefault("obs_bridge", str(self.store.state_dir / f"{project}_obs_bridge.log"))
            logs.setdefault("studio", str(self.store.state_dir / f"{project}_studio.log"))

            started_roles: list[str] = []
            studio_was_started = False
            try:
                studio_identity = self.live_role(data, "studio")
                if studio_identity is None:
                    candidates = find_unowned_studio_candidates(rbxl_path, self.controller, self.managed_pids_locked())
                    if len(candidates) > 1:
                        pids = ", ".join(str(candidate[0].pid) for candidate in candidates)
                        raise LauncherError(
                            f"multiple live Studio processes appear to own {rbxl_path.name} (pids {pids}).",
                            "Reusing an unowned Studio must be unambiguous to avoid duplicate place windows.",
                            "Close the extra Studio windows or retry after only one instance has this rbxl open.",
                        )
                    if candidates:
                        studio_identity, evidence = candidates[0]
                        put_process(data, "studio", studio_identity)
                        self.out(f"Reusing unowned Studio pid {studio_identity.pid} for {rbxl_path.name} ({evidence}); no rebuild or duplicate launch.")

                capture_script = self.repo_root / "scripts" / "obs_capture_bridge.py"
                if with_capture and not capture_script.is_file():
                    raise LauncherError(
                        "--with-capture was requested but scripts/obs_capture_bridge.py does not exist.",
                        "Capture automation requires the repository capture bridge before any background process is started.",
                        "Restore scripts/obs_capture_bridge.py or retry without --with-capture.",
                    )

                discovery: StudioDiscovery | None = None
                if studio_identity is None:
                    discovery = self.discover_studio()
                    if discovery.path is None:
                        if discovery.source == "ROBLOX_STUDIO_PATH invalid":
                            raise LauncherError(
                                "ROBLOX_STUDIO_PATH is set but does not point to an existing file.",
                                "The explicit Studio path override must be a valid Roblox Studio executable.",
                                "Fix ROBLOX_STUDIO_PATH or unset it so the launcher can auto-discover Studio.",
                            )
                        raise LauncherError(
                            f"Roblox Studio executable was not found ({discovery.source}).",
                            "Windows installs are discovered under Roblox/Versions/version-*; macOS installs under Applications/RobloxStudio.app.",
                            "Install Roblox Studio or set ROBLOX_STUDIO_PATH to the exact executable. Use --dry-run on headless machines.",
                        )
                    if no_build:
                        if not rbxl_path.is_file():
                            raise LauncherError(
                                f"--no-build was used but {rbxl_path} does not exist.",
                                "Studio requires an existing built place file when the build step is disabled.",
                                "Build once without --no-build, or remove --no-build from this invocation.",
                            )
                    else:
                        self.build_place(project, project_file, rbxl_path)
                elif no_build and not rbxl_path.is_file():
                    self.out(f"{rbxl_path.name} is already open in Studio; continuing without requiring the file on disk.")

                if conflicts:
                    for owner in sorted(conflicts):
                        self.out(f"--switch: stopping managed session {owner} before starting {project}.")
                        report = self.down_locked(owner, keep_studio=False, require_studio_closed=True)
                        if report.studio_left:
                            raise LauncherError(
                                f"Studio pid(s) {', '.join(map(str, report.studio_left))} from {owner} remained open after graceful close requests.",
                                "A same-port switch must not continue while an old Studio can auto-connect to the new project.",
                                "Close that Studio manually, retry --switch, or start this project on a different --port.",
                            )

                rojo_log = Path(logs["rojo"])
                if rojo_existing is not None and original_port == port:
                    try:
                        self.require_rojo_ready(port, rojo_existing, ROJO_READY_TIMEOUT_SECONDS)
                    except TimeoutError as exc:
                        raise LauncherError(
                            f"reused rojo serve did not remain ready on 127.0.0.1:{port} ({exc}).",
                            "A reused Rojo process must be live, accept TCP and own the requested port before Studio starts.",
                            f"Inspect {rojo_log}, fix the project or dependency error, then retry.",
                        ) from exc
                    self.out(f"Reusing ready managed rojo serve pid {rojo_existing.pid} on port {port}.")
                else:
                    if rojo_existing is not None:
                        self.stop_identity(rojo_existing, "rojo")
                        remove_process(data, "rojo")
                    rojo_command = ["rojo", "serve", repo_relative(self.repo_root, project_file), "--port", str(port)]
                    rojo = self.controller.start(rojo_command, self.repo_root, rojo_log, "rojo")
                    put_process(data, "rojo", rojo)
                    started_roles.append("rojo")
                    refresh_top_level(data)
                    self.store.save(project, data)
                    try:
                        self.require_rojo_ready(port, rojo, ROJO_READY_TIMEOUT_SECONDS)
                    except TimeoutError as exc:
                        raise LauncherError(
                            f"rojo serve did not listen on 127.0.0.1:{port} within {ROJO_READY_TIMEOUT_SECONDS:.0f}s ({exc}).",
                            "Rojo must be live, accept TCP and own the requested port before Studio starts.",
                            f"Inspect {rojo_log}, fix the project or dependency error, then retry.",
                        ) from exc
                    self.out(f"rojo serve ready on 127.0.0.1:{port} (pid {rojo.pid}).")

                if with_capture:
                    healthy_reuse = False
                    bridge_existing = self.live_role(data, "obs_bridge")
                    if bridge_existing is not None:
                        try:
                            payload = self.capture_health(capture_port)
                            acceptable, reason = self.capture_health_acceptable(payload)
                            healthy_reuse = acceptable
                            if payload.get("dryRun") is True:
                                self.out("Existing capture bridge reports dryRun=true; rejecting it and restarting a real bridge.")
                            elif not acceptable:
                                self.out(f"Existing capture bridge is unhealthy ({reason}); restarting it.")
                        except (TimeoutError, OSError, json.JSONDecodeError):
                            self.out("Existing capture bridge did not answer /health; restarting it.")
                    if healthy_reuse:
                        self.out(f"Reusing healthy capture bridge pid {bridge_existing.pid} on port {capture_port}.")
                    else:
                        if bridge_existing is not None or process_from(data, "obs_bridge_launcher") is not None:
                            self.stop_capture(data)
                        capture_command = [
                            "uv",
                            "run",
                            "scripts/obs_capture_bridge.py",
                            "--port",
                            str(capture_port),
                        ]
                        capture_log = Path(logs["obs_bridge"])
                        launcher = self.controller.start(capture_command, self.repo_root, capture_log, "obs_bridge_launcher")
                        put_process(data, "obs_bridge_launcher", launcher)
                        started_roles.append("obs_bridge")
                        refresh_top_level(data)
                        self.store.save(project, data)
                        self.wait_capture_health(capture_port)
                        child = self.find_bridge_child(launcher, capture_port)
                        bridge_identity = child or launcher
                        put_process(data, "obs_bridge", bridge_identity)
                        refresh_top_level(data)
                        self.store.save(project, data)
                        self.out(f"capture bridge healthy on 127.0.0.1:{capture_port} (pid {bridge_identity.pid}).")

                if studio_identity is None:
                    if discovery is None or discovery.path is None:
                        raise LauncherError(
                            "internal launch-plan error: Studio discovery was not completed before launch.",
                            "The launcher validates Studio before starting any background process.",
                            "Retry; if this persists, report the launcher state before the failure.",
                        )
                    studio_command = [str(discovery.path), str(rbxl_path)]
                    studio_log = Path(logs["studio"])
                    studio = self.controller.start(studio_command, self.repo_root, studio_log, "studio")
                    put_process(data, "studio", studio)
                    started_roles.append("studio")
                    studio_was_started = True
                    refresh_top_level(data)
                    self.store.save(project, data)
                    self.sleep(STUDIO_SETTLE_SECONDS)
                    if not self.controller.is_live(studio, "studio"):
                        raise LauncherError(
                            f"Roblox Studio pid {studio.pid} exited during initial place load.",
                            "Studio must remain alive after opening the built rbxl before the session is considered up.",
                            f"Inspect {studio_log} and try opening {rbxl_path} manually for the full Studio error.",
                        )
                    self.out(f"Roblox Studio launched with {rbxl_path.name} (pid {studio.pid}).")
                else:
                    put_process(data, "studio", studio_identity)

                refresh_top_level(data)
                self.store.save(project, data)
            except BaseException:
                self.rollback_started(project, data, started_roles, studio_was_started, preexisting_data)
                raise

        self.out(f"{project}: studio environment is up.")
        self.print_session_summary(data)
        return 0

    def find_bridge_child(self, launcher: ProcessIdentity, capture_port: int) -> ProcessIdentity | None:
        def matches_port(identity: ProcessIdentity) -> bool:
            if not role_matches(identity, "obs_bridge"):
                return False
            for index, part in enumerate(identity.cmdline[:-1]):
                if part == "--port" and identity.cmdline[index + 1] == str(capture_port):
                    return True
            return False

        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            for child in self.controller.descendants(launcher):
                if matches_port(child):
                    return child
            # uv normally waits for its Python child, but on platforms or in
            # error paths where it exits early the child can already be
            # reparented.  A port-scoped process scan prevents that child from
            # becoming an untracked orphan.
            for identity in self.controller.iter_processes():
                if matches_port(identity):
                    return identity
            self.sleep(0.1)
        return None

    def rollback_started(
        self,
        project: str,
        data: dict[str, Any],
        started_roles: list[str],
        studio_was_started: bool,
        preexisting_data: dict[str, Any] | None,
    ) -> None:
        if not started_roles:
            return
        self.out(f"Rolling back partial start for {project}.")
        if "obs_bridge" in started_roles:
            self.stop_capture(data)
        if "rojo" in started_roles:
            self.stop_rojo(data)

        leftover_studio: ProcessIdentity | None = None
        if "studio" in started_roles and studio_was_started:
            studio = process_from(data, "studio")
            if studio is not None and self.controller.is_live(studio, "studio"):
                result = self.controller.request_studio_close(studio)
                if result == "requested":
                    if not self.controller.wait_gone(studio, 3.0):
                        self.out(f"warning: Studio pid {studio.pid} did not exit during rollback; leaving it running safely.")
                        leftover_studio = studio
                elif result != "stale":
                    self.out(f"warning: Studio rollback close unsupported ({result}); leaving pid {studio.pid} running safely.")
                    leftover_studio = studio

        if preexisting_data is not None:
            restored = copy.deepcopy(preexisting_data)
            processes = restored.setdefault("processes", {})
            for role, raw in list(processes.items()):
                identity = ProcessIdentity.from_json(raw)
                if identity is None or not self.controller.is_live(identity, role):
                    processes.pop(role, None)
            if leftover_studio is not None and self.controller.is_live(leftover_studio, "studio"):
                processes["studio"] = leftover_studio.to_json()
            refresh_top_level(restored)
            if processes:
                self.store.save(project, restored)
                self.out(f"{project}: previous live session state was preserved after rollback.")
            else:
                self.store.remove(project)
            return

        if leftover_studio is not None and self.controller.is_live(leftover_studio, "studio"):
            residual = copy.deepcopy(data)
            processes = residual.setdefault("processes", {})
            for role in list(processes):
                if role != "studio":
                    processes.pop(role, None)
            processes["studio"] = leftover_studio.to_json()
            refresh_top_level(residual)
            self.store.save(project, residual)
            self.out(f"{project}: rollback kept track of the leftover managed Studio process.")
            return
        self.store.remove(project)

    def dry_up(
        self,
        project: str,
        project_file: Path,
        rbxl_path: Path,
        port: int,
        capture_port: int,
        with_capture: bool,
        no_build: bool,
        switch: bool,
    ) -> int:
        sessions = self.store.load_all()
        data = sessions.get(project)
        conflicts = self.conflict_projects_locked(port, capture_port, project, with_capture)
        if conflicts and not switch:
            owners = ", ".join(sorted(conflicts))
            raise LauncherError(
                f"requested port configuration is already owned by managed session(s): {owners}.",
                "A cross-project same-port switch requires explicit consent.",
                "Retry with --switch, or choose another --port/--capture-port for parallel sessions.",
            )

        rojo_existing = self.live_role(data, "rojo") if data else None
        owner_pid = self.controller.port_owner(port)
        if owner_pid is not None and owner_pid >= 0:
            matches_existing = rojo_existing is not None and self.identity_tree_matches(rojo_existing, owner_pid)
            allowed_switch_owner = switch and self.conflict_owns_rojo_pid(conflicts, owner_pid)
            if not matches_existing and not allowed_switch_owner:
                raise self.external_port_error(port, owner_pid)
        if with_capture:
            capture_owner = self.controller.port_owner(capture_port)
            if capture_owner is not None and capture_owner >= 0:
                allowed_switch_capture = switch and self.conflict_owns_capture_pid(conflicts, capture_owner)
                if not self.capture_owner_is_managed(data, capture_owner) and not allowed_switch_capture:
                    raise LauncherError(
                        f"capture port 127.0.0.1:{capture_port} is owned by an unmanaged process.",
                        "Dry-run validation must reject the same external capture-port ownership as a real launch.",
                        "Close that process or retry with --capture-port <free-port>.",
                    )

        missing = missing_project_paths(project_file)
        studio_identity = self.live_role(data, "studio") if data else None
        candidates = [] if studio_identity is not None else find_unowned_studio_candidates(rbxl_path, self.controller, self.managed_pids_locked())
        already = self.is_idempotent(data, port, with_capture, capture_port)

        self.out(f"dry-run: project {project}")
        self.out(f"dry-run: project file {project_file}")
        if already:
            self.out("dry-run: existing session is already up; real run would return without rebuilding or duplicating processes")
            self.out(f"dry-run: atomic session state is already present under {self.store.state_dir}")
            return 0

        if len(candidates) > 1:
            pids = ", ".join(str(candidate[0].pid) for candidate in candidates)
            raise LauncherError(
                f"multiple live Studio processes appear to own {rbxl_path.name} (pids {pids}).",
                "Reusing an unowned Studio must be unambiguous to avoid duplicate place windows.",
                "Close the extra Studio windows or retry after only one instance has this rbxl open.",
            )

        capture_script = self.repo_root / "scripts" / "obs_capture_bridge.py"
        if with_capture and not capture_script.is_file():
            raise LauncherError(
                "--with-capture was requested but scripts/obs_capture_bridge.py does not exist.",
                "Capture automation requires the repository capture bridge before any background process is started.",
                "Restore scripts/obs_capture_bridge.py or retry without --with-capture.",
            )

        discovery = self.discover_studio()
        if discovery.source == "ROBLOX_STUDIO_PATH invalid":
            raise LauncherError(
                "ROBLOX_STUDIO_PATH is set but does not point to an existing file.",
                "Even a dry-run must reject an explicit Studio path that cannot be used.",
                "Fix ROBLOX_STUDIO_PATH or unset it so auto-discovery can be planned.",
            )

        reusable_studio = studio_identity is not None or bool(candidates)
        if no_build and not reusable_studio and not rbxl_path.is_file():
            raise LauncherError(
                f"--no-build was used but {rbxl_path} does not exist.",
                "Studio requires an existing built place file when the build step is disabled.",
                "Build once without --no-build, or remove --no-build from this invocation.",
            )

        if candidates:
            self.out(f"dry-run: unowned Studio candidate pid {candidates[0][0].pid} would be reused; build and duplicate launch would be skipped")
        elif studio_identity is not None:
            self.out(f"dry-run: recorded Studio pid {studio_identity.pid} would be reused; duplicate launch would be skipped")

        project_arg = repo_relative(self.repo_root, project_file)
        rbxl_arg = repo_relative(self.repo_root, rbxl_path)
        if missing and not reusable_studio:
            self.out(f"dry-run: setup/build because inputs are missing: {printable_command(['mise', 'run', 'build', project])}")
        elif not no_build and not reusable_studio:
            self.out(f"dry-run: build {printable_command(['rojo', 'build', project_arg, '-o', rbxl_arg])}")
        elif no_build:
            self.out("dry-run: build skipped by --no-build")

        if conflicts:
            owners = ", ".join(sorted(conflicts))
            self.out(f"dry-run: --switch would stop managed session(s) {owners} only after validation and build succeed")
        self.out(f"dry-run: start first {printable_command(['rojo', 'serve', project_arg, '--port', str(port)])}")
        self.out(f"dry-run: wait for TCP 127.0.0.1:{port} and verify its owner before Studio launch")
        if with_capture:
            self.out(
                "dry-run: capture "
                + printable_command(["uv", "run", "scripts/obs_capture_bridge.py", "--port", str(capture_port)])
                + "; require /health ok=true connected=true dryRun=false"
            )
        if discovery.path:
            self.out(f"dry-run: Studio discovered via {discovery.source}: {discovery.path}")
            if reusable_studio:
                self.out("dry-run: Studio launch would be skipped to avoid duplicating the open place")
            else:
                self.out(f"dry-run: launch after rojo {printable_command([str(discovery.path), str(rbxl_path)])}")
        else:
            self.out(f"dry-run: Studio not installed/found ({discovery.source}); headless plan still valid")
        self.out(f"dry-run: confirm the Rojo plugin connection to 127.0.0.1:{port} separately; process readiness does not prove actual sync")
        self.out(f"dry-run: atomic session state would be written under {self.store.state_dir}")
        return 0

    def down(self, project: str | None, all_projects: bool = False, keep_studio: bool = False) -> int:
        with self.store.locked():
            sessions = self.store.load_all()
            if all_projects:
                targets = sorted(sessions)
                if not targets:
                    self.out("No launcher sessions are recorded.")
                    return 0
            elif project:
                require_project(self.repo_root, project)
                targets = [project]
            else:
                liveish = sorted(sessions)
                if len(liveish) == 1:
                    targets = liveish
                elif not liveish:
                    raise LauncherError(
                        "no project was specified and no launcher sessions exist.",
                        "down requires a project name unless exactly one session is recorded.",
                        "Use down <project> or down --all.",
                    )
                else:
                    raise LauncherError(
                        f"multiple launcher sessions exist: {', '.join(liveish)}.",
                        "down without a project is unambiguous only when one session exists.",
                        "Use down <project> or down --all.",
                    )
            reports = [self.down_locked(target, keep_studio=keep_studio) for target in targets]
        for report in reports:
            if report.missing:
                self.out(f"{report.project}: no session state found.")
        return 0

    def print_session_summary(self, data: dict[str, Any]) -> None:
        if not data:
            return
        refresh_top_level(data)
        logs = data.get("logs") if isinstance(data.get("logs"), dict) else {}
        self.out(
            "session: "
            f"project={data.get('project')} port={data.get('port')} "
            f"rojo_pid={data.get('rojo_pid')} studio_pid={data.get('studio_pid')} "
            f"obs_bridge_pid={data.get('obs_bridge_pid')}"
        )
        if logs:
            self.out("logs: " + ", ".join(f"{name}={path}" for name, path in sorted(logs.items())))

    def status(self) -> int:
        projects = discover_projects(self.repo_root)
        self.out("projects: " + (", ".join(projects) if projects else "(none)"))
        sessions = self.store.load_all()
        if not sessions:
            self.out("sessions: none")
            return 0
        self.out("sessions:")
        for project, data in sorted(sessions.items()):
            if data.get("invalid"):
                self.out(f"  {project}: invalid session JSON")
                continue
            parts = [f"port={data.get('port')}"]
            for role, label in (("rojo", "rojo"), ("studio", "studio"), ("obs_bridge", "capture")):
                identity = process_from(data, role)
                if identity is None:
                    parts.append(f"{label}=absent")
                elif self.controller.is_live(identity, role):
                    managed = "managed" if identity.managed else "unmanaged"
                    parts.append(f"{label}=live:{identity.pid}:{managed}")
                else:
                    parts.append(f"{label}=stale:{identity.pid}")
            logs = data.get("logs") if isinstance(data.get("logs"), dict) else {}
            if logs:
                parts.append("logs=" + ",".join(f"{key}:{value}" for key, value in sorted(logs.items())))
            self.out(f"  {project}: " + " ".join(parts))
        return 0


class FakeProcessController:
    """In-memory process controller used only by --self-test."""

    def __init__(self):
        self.next_pid = 1000
        self.next_create_time = 1_800_000_000.0
        self.processes: dict[int, tuple[ProcessIdentity, bool]] = {}
        self.children_map: dict[int, list[int]] = {}
        self.events: list[tuple[Any, ...]] = []
        self.ports: dict[int, int] = {}
        self.health: dict[int, dict[str, Any]] = {}
        self.close_supported = True
        self.fail_terminate_pids: set[int] = set()

    def _allocate(self, command: list[str], role: str, parent: int | None = None) -> ProcessIdentity:
        pid = self.next_pid
        self.next_pid += 1
        self.next_create_time += 0.01
        identity = ProcessIdentity(
            pid=pid,
            exe=command[0],
            cmdline=list(command),
            create_time=self.next_create_time,
            name=Path(command[0]).name,
        )
        self.processes[pid] = (identity, True)
        if parent is not None:
            self.children_map.setdefault(parent, []).append(pid)
        self.events.append(("start", role, pid, list(command)))
        return identity

    def add_manual(self, command: list[str], role: str = "studio") -> ProcessIdentity:
        return self._allocate(command, role)

    def start(self, command: list[str], cwd: Path, log_path: Path, role: str) -> ProcessIdentity:
        identity = self._allocate(command, role)
        if role == "rojo":
            port = int(command[command.index("--port") + 1])
            self.ports[port] = identity.pid
            self.events.append(("rojo-listen", port, identity.pid))
        if role == "obs_bridge_launcher":
            port = int(command[command.index("--port") + 1])
            child_command = [sys.executable, "scripts/obs_capture_bridge.py", "--port", str(port)]
            child = self._allocate(child_command, "obs_bridge", parent=identity.pid)
            self.ports[port] = child.pid
            self.health.setdefault(port, {"ok": True, "connected": True, "dryRun": False})
        return identity

    def identity(self, pid: int) -> ProcessIdentity | None:
        row = self.processes.get(pid)
        if not row or not row[1]:
            return None
        return row[0]

    def same(self, stored: ProcessIdentity) -> bool:
        current = self.identity(stored.pid)
        return current is not None and identity_matches(current, stored)

    def is_live(self, stored: ProcessIdentity | None, role: str | None = None) -> bool:
        return stored is not None and self.same(stored) and (role is None or role_matches(stored, role))

    def terminate(self, stored: ProcessIdentity, force_after: float = 4.0) -> str:
        if not self.same(stored):
            return "stale"
        self.events.append(("terminate", stored.pid, list(stored.cmdline)))
        if stored.pid in self.fail_terminate_pids:
            return "failed"
        self._mark_dead(stored.pid)
        return "stopped"

    def _mark_dead(self, pid: int) -> None:
        if pid in self.processes:
            self.processes[pid] = (self.processes[pid][0], False)
        for port, owner in list(self.ports.items()):
            if owner == pid:
                del self.ports[port]
        for pid_child in self.children_map.get(pid, []):
            # The test terminates children explicitly first; do not cascade here.
            pass

    def descendants(self, root: ProcessIdentity) -> list[ProcessIdentity]:
        result: list[ProcessIdentity] = []
        stack = list(self.children_map.get(root.pid, []))
        while stack:
            pid = stack.pop(0)
            identity = self.identity(pid)
            if identity is not None:
                result.append(identity)
            stack.extend(self.children_map.get(pid, []))
        return result

    def wait_gone(self, stored: ProcessIdentity, timeout: float) -> bool:
        return not self.same(stored)

    def tcp_open(self, port: int, host: str = "127.0.0.1") -> bool:
        return port in self.ports

    def wait_tcp(self, port: int, timeout: float, process: ProcessIdentity | None = None) -> None:
        self.events.append(("wait-tcp", port))
        if port not in self.ports:
            raise TimeoutError(f"fake port {port} not listening")

    def port_owner(self, port: int) -> int | None:
        return self.ports.get(port)

    def iter_processes(self) -> list[ProcessIdentity]:
        return [identity for identity, alive in self.processes.values() if alive]

    def get_json(self, url: str, timeout: float = 1.0) -> dict[str, Any]:
        port = int(url.rsplit(":", 1)[1].split("/", 1)[0])
        self.events.append(("health", port))
        if port not in self.health:
            raise TimeoutError("fake health endpoint absent")
        return dict(self.health[port])

    def request_studio_close(self, stored: ProcessIdentity) -> str:
        if not self.close_supported:
            return "unsupported"
        if not self.is_live(stored, "studio"):
            return "stale"
        self.events.append(("close-studio", stored.pid))
        self._mark_dead(stored.pid)
        return "requested"


def self_test() -> int:
    checks = 0

    def check(condition: bool, message: str) -> None:
        nonlocal checks
        if not condition:
            raise AssertionError(message)
        checks += 1

    def make_repo(root: Path, projects: list[str]) -> None:
        (root / "scripts").mkdir(parents=True, exist_ok=True)
        (root / "scripts" / "obs_capture_bridge.py").write_text("# fake bridge\n", encoding="utf-8")
        for project in projects:
            directory = root / "games" / project / "src"
            directory.mkdir(parents=True, exist_ok=True)
            (directory / "main.server.luau").write_text("return nil\n", encoding="utf-8")
            (root / "games" / project / "default.project.json").write_text(
                json.dumps({"name": project, "tree": {"$className": "DataModel", "ServerScriptService": {"Main": {"$path": "src"}}}}),
                encoding="utf-8",
            )

    def fake_runner_factory(root: Path, events: list[tuple[Any, ...]]) -> Runner:
        def runner(command: list[str], cwd: Path) -> None:
            events.append(("run", list(command)))
            if len(command) >= 5 and command[0] == "rojo" and command[1] == "build":
                output = Path(command[command.index("-o") + 1])
                if not output.is_absolute():
                    output = cwd / output
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(b"fake-rbxl")
            if len(command) == 4 and command[:3] == ["mise", "run", "build"]:
                output = root / "build" / f"{command[3]}.rbxl"
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(b"fake-rbxl")

        return runner

    def make_launcher(root: Path, projects: list[str]) -> tuple[StudioLauncher, FakeProcessController, list[tuple[Any, ...]], list[str]]:
        make_repo(root, projects)
        fake_studio = root / "fake-tools" / "RobloxStudioBeta.exe"
        fake_studio.parent.mkdir(parents=True, exist_ok=True)
        fake_studio.write_bytes(b"fake-studio")
        discovery = StudioDiscovery(fake_studio, "self-test", [fake_studio])
        controller = FakeProcessController()
        runner_events: list[tuple[Any, ...]] = []
        lines: list[str] = []
        launcher = StudioLauncher(
            root,
            controller=controller,
            runner=fake_runner_factory(root, runner_events),
            out=lines.append,
            sleep=lambda _seconds: None,
            studio_discovery=lambda: discovery,
        )
        return launcher, controller, runner_events, lines

    with tempfile.TemporaryDirectory() as temp:
        temp_root = Path(temp)

        # OS discovery uses fake versioned Windows directories and fake macOS app roots.
        win_local = temp_root / "win-local"
        old_exe = win_local / "Roblox" / "Versions" / "version-old" / "RobloxStudioBeta.exe"
        new_exe = win_local / "Roblox" / "Versions" / "version-new" / "RobloxStudioBeta.exe"
        old_exe.parent.mkdir(parents=True)
        new_exe.parent.mkdir(parents=True)
        old_exe.write_bytes(b"old")
        new_exe.write_bytes(b"new")
        os.utime(old_exe, (1000, 1000))
        os.utime(new_exe, (2000, 2000))
        found_windows = discover_studio("windows", {"LOCALAPPDATA": str(win_local)})
        check(found_windows.path == new_exe, "Windows discovery did not select the newest version-* Studio executable")
        override = temp_root / "override" / "RobloxStudioBeta.exe"
        override.parent.mkdir()
        override.write_bytes(b"override")
        found_override = discover_studio("windows", {"LOCALAPPDATA": str(win_local), "ROBLOX_STUDIO_PATH": str(override)})
        check(found_override.path == override, "ROBLOX_STUDIO_PATH did not take priority")
        mac_root = temp_root / "mac-apps"
        mac_exe = mac_root / "RobloxStudio.app" / "Contents" / "MacOS" / "RobloxStudio"
        mac_exe.parent.mkdir(parents=True)
        mac_exe.write_bytes(b"mac")
        found_mac = discover_studio("macos", {}, mac_roots=[mac_root])
        check(found_mac.path == mac_exe, "macOS discovery did not find the fake RobloxStudio.app executable")

        # Fake end-to-end startup validates command/readiness order and exact state identity.
        repo_a = temp_root / "repo-a"
        launcher, controller, runner_events, _lines = make_launcher(repo_a, ["alpha", "beta"])
        result = launcher.up("alpha", with_capture=True)
        events = controller.events
        # Validate the first rojo start is before readiness, capture, and Studio start.
        first_rojo_index = next(i for i, event in enumerate(events) if event[0] == "start" and event[1] == "rojo")
        first_wait_index = next(i for i, event in enumerate(events) if event[0] == "wait-tcp")
        first_capture_index = next(i for i, event in enumerate(events) if event[0] == "start" and event[1] == "obs_bridge_launcher")
        first_health_index = next(i for i, event in enumerate(events) if event[0] == "health")
        first_studio_index = next(i for i, event in enumerate(events) if event[0] == "start" and event[1] == "studio")
        check(result == 0, "fake up did not return success")
        check(first_rojo_index < first_wait_index < first_capture_index < first_health_index < first_studio_index, "startup order was not rojo -> TCP readiness -> capture -> capture health -> Studio")
        check(any(event[0] == "run" and event[1][:2] == ["rojo", "build"] for event in runner_events), "rojo build did not run before process startup")
        state_path = repo_a / STATE_DIR_NAME / "alpha.json"
        check(state_path.is_file(), "atomic per-project session JSON was not written")
        state = json.loads(state_path.read_text(encoding="utf-8"))
        check({"project", "port", "rbxl_path", "rojo_pid", "studio_pid", "obs_bridge_pid", "started_at"} <= set(state), "session JSON is missing required top-level fields")
        for role in ("rojo", "studio", "obs_bridge", "obs_bridge_launcher"):
            process = state["processes"].get(role)
            check(isinstance(process, dict) and process.get("exe") and process.get("cmdline") and isinstance(process.get("create_time"), float), f"{role} identity lacks exact executable/command/create_time")
        check(not (repo_a / STATE_DIR_NAME / "alpha.tmp").exists(), "temporary session JSON was left behind")

        # Idempotency: a repeated up performs no duplicate build, rojo, capture or Studio start.
        counts_before = {
            "build": sum(1 for event in runner_events if event[1][:2] == ["rojo", "build"]),
            "rojo": sum(1 for event in controller.events if event[0] == "start" and event[1] == "rojo"),
            "studio": sum(1 for event in controller.events if event[0] == "start" and event[1] == "studio"),
        }
        check(launcher.up("alpha", with_capture=True) == 0, "idempotent up failed")
        counts_after = {
            "build": sum(1 for event in runner_events if event[1][:2] == ["rojo", "build"]),
            "rojo": sum(1 for event in controller.events if event[0] == "start" and event[1] == "rojo"),
            "studio": sum(1 for event in controller.events if event[0] == "start" and event[1] == "studio"),
        }
        check(counts_before == counts_after, "idempotent up rebuilt or duplicated processes")

        # Same-port collision needs explicit --switch; consent performs cleanup in order.
        try:
            launcher.up("beta")
        except LauncherError as exc:
            check("--switch" in (exc.fix or ""), "port collision error did not include --switch guidance")
        else:
            raise AssertionError("same-port beta up unexpectedly succeeded without --switch")
        beta_studio_before = sum(1 for event in controller.events if event[0] == "start" and event[1] == "studio")
        check(launcher.up("beta", switch=True) == 0, "--switch beta up failed")
        check(any(event[0] == "terminate" for event in controller.events), "--switch did not terminate the old managed rojo/capture process")
        check(any(event[0] == "close-studio" for event in controller.events), "--switch did not use a graceful Studio close request")
        check(not any(event[0] == "terminate" and "RobloxStudio" in " ".join(event[2]) for event in controller.events if len(event) > 2), "Studio was force-terminated")
        check(sum(1 for event in controller.events if event[0] == "start" and event[1] == "studio") == beta_studio_before + 1, "--switch did not start exactly one replacement Studio")

        # down cleans state and never force-closes Studio.
        check(launcher.down("beta") == 0, "down failed")
        check(not (repo_a / STATE_DIR_NAME / "beta.json").exists(), "down did not remove beta session JSON")
        check(any(event[0] == "close-studio" for event in controller.events), "down did not request graceful Studio close")

        # --keep-studio removes launcher ownership while leaving the managed Studio process alive.
        check(launcher.up("beta") == 0, "up before --keep-studio down failed")
        kept_state = json.loads(launcher.store.session_path("beta").read_text(encoding="utf-8"))
        kept_studio = ProcessIdentity.from_json(kept_state["processes"]["studio"])
        close_events_before = sum(1 for event in controller.events if event[0] == "close-studio")
        check(launcher.down("beta", keep_studio=True) == 0, "--keep-studio down failed")
        check(not launcher.store.session_path("beta").exists(), "--keep-studio down did not remove launcher state")
        check(kept_studio is not None and controller.is_live(kept_studio, "studio"), "--keep-studio down closed Studio")
        check(sum(1 for event in controller.events if event[0] == "close-studio") == close_events_before, "--keep-studio sent a close request")

        # If graceful Studio close is unsupported, --switch fails before disrupting the old backend.
        repo_switch_block = temp_root / "repo-switch-block"
        launcher_s, controller_s, _runner_s, _lines_s = make_launcher(repo_switch_block, ["one", "two"])
        check(launcher_s.up("one") == 0, "setup for unsupported-close switch test failed")
        controller_s.close_supported = False
        terminations_before = sum(1 for event in controller_s.events if event[0] == "terminate")
        try:
            launcher_s.up("two", switch=True)
        except LauncherError as exc:
            check("remained open" in exc.reason, "unsupported-close switch failure did not explain the open Studio")
        else:
            raise AssertionError("--switch continued even though Studio could not be closed")
        check(sum(1 for event in controller_s.events if event[0] == "terminate") == terminations_before, "unsupported-close switch terminated backend processes")
        check(launcher_s.store.session_path("one").is_file(), "unsupported-close switch removed the old session state")

        # Stale PID state is cleaned without terminating a reused/wrong process.
        stale = new_session("alpha", DEFAULT_ROJO_PORT, DEFAULT_CAPTURE_PORT, repo_a / "build" / "alpha.rbxl")
        reused_pid_process = controller.add_manual(["rojo", "serve", "other.project.json"], "rojo")
        stale_identity = ProcessIdentity(
            reused_pid_process.pid,
            reused_pid_process.exe,
            list(reused_pid_process.cmdline),
            reused_pid_process.create_time + 1.0,
            reused_pid_process.name,
        )
        put_process(stale, "rojo", stale_identity)
        refresh_top_level(stale)
        launcher.store.save("alpha", stale)
        before_events = len(controller.events)
        check(launcher.down("alpha") == 0, "stale down failed")
        check(not launcher.store.session_path("alpha").exists(), "stale session JSON was not removed")
        check(len(controller.events) == before_events, "stale PID cleanup attempted process termination")
        check(controller.is_live(reused_pid_process, "rojo"), "stale PID cleanup killed a reused PID owned by another command")

        # Rollback after a failed Studio start preserves a pre-existing healthy rojo session.
        repo_partial = temp_root / "repo-partial"
        launcher_p, controller_p, _runner_p, _lines_p = make_launcher(repo_partial, ["zeta"])
        check(launcher_p.up("zeta") == 0, "setup for partial rollback preservation failed")
        first_state = json.loads(launcher_p.store.session_path("zeta").read_text(encoding="utf-8"))
        first_studio_pid = first_state["studio_pid"]
        rojo_pid = first_state["rojo_pid"]
        controller_p._mark_dead(first_studio_pid)
        original_start_p = controller_p.start

        def exiting_studio_start(command: list[str], cwd: Path, log_path: Path, role: str) -> ProcessIdentity:
            identity = original_start_p(command, cwd, log_path, role)
            if role == "studio":
                controller_p._mark_dead(identity.pid)
            return identity

        controller_p.start = exiting_studio_start  # type: ignore[method-assign]
        try:
            launcher_p.up("zeta")
        except LauncherError as exc:
            check("exited during initial place load" in exc.reason, "failed Studio rollback did not report the load failure")
        else:
            raise AssertionError("a Studio that exits during initial load was accepted")
        restored_state = json.loads(launcher_p.store.session_path("zeta").read_text(encoding="utf-8"))
        check(restored_state["rojo_pid"] == rojo_pid, "rollback did not preserve the reusable rojo session")
        check(not any(event[0] == "terminate" and event[1] == rojo_pid for event in controller_p.events), "rollback terminated the pre-existing rojo process")

        # A dry-run capture bridge is rejected and the partially started rojo process rolls back.
        repo_b = temp_root / "repo-b"
        launcher_b, controller_b, _runner_b, _lines_b = make_launcher(repo_b, ["gamma"])
        original_start = controller_b.start

        def dry_capture_start(command: list[str], cwd: Path, log_path: Path, role: str) -> ProcessIdentity:
            identity = original_start(command, cwd, log_path, role)
            if role == "obs_bridge_launcher":
                port = int(command[command.index("--port") + 1])
                controller_b.health[port] = {"ok": True, "connected": True, "dryRun": True}
            return identity

        controller_b.start = dry_capture_start  # type: ignore[method-assign]
        try:
            launcher_b.up("gamma", with_capture=True)
        except LauncherError as exc:
            check("dryRun" in exc.reason or "dry-run" in exc.reason, "capture dry-run rejection reason missing")
        else:
            raise AssertionError("dry-run capture bridge was accepted")
        check(not launcher_b.store.session_path("gamma").exists(), "partial capture failure left session state")
        check(any(event[0] == "terminate" for event in controller_b.events), "partial capture failure did not roll back rojo")
        uv_pid = next(event[2] for event in controller_b.events if event[0] == "start" and event[1] == "obs_bridge_launcher")
        bridge_pid = next(event[2] for event in controller_b.events if event[0] == "start" and event[1] == "obs_bridge")
        terminate_order = [event[1] for event in controller_b.events if event[0] == "terminate"]
        check(bridge_pid in terminate_order and uv_pid in terminate_order, "capture rollback did not terminate both uv and its Python child")
        check(terminate_order.index(bridge_pid) < terminate_order.index(uv_pid), "capture rollback orphaned the uv child by terminating the parent first")

        # A live unowned Studio with the same .rbxl lock is reused: no kill, rebuild or duplicate.
        repo_c = temp_root / "repo-c"
        launcher_c, controller_c, runner_c, _lines_c = make_launcher(repo_c, ["delta"])
        rbxl = repo_c / "build" / "delta.rbxl"
        rbxl.parent.mkdir(parents=True)
        rbxl.write_bytes(b"existing")
        manual_studio = controller_c.add_manual(["C:/Studio/RobloxStudioBeta.exe", str(rbxl)], "studio")
        Path(str(rbxl) + ".lock").write_text(f"{manual_studio.pid}\nRobloxStudioBeta\nMACHINE\nGUID\n", encoding="utf-8")
        studio_starts_before = sum(1 for event in controller_c.events if event[0] == "start" and event[1] == "studio")
        check(launcher_c.up("delta") == 0, "unowned Studio reuse up failed")
        check(not any(event[0] == "run" and event[1][:2] == ["rojo", "build"] for event in runner_c), "unowned same-rbxl reuse rebuilt the place")
        studio_starts_after = sum(1 for event in controller_c.events if event[0] == "start" and event[1] == "studio")
        check(studio_starts_after == studio_starts_before, "unowned same-rbxl reuse launched a duplicate Studio")
        adopted_state = json.loads(launcher_c.store.session_path("delta").read_text(encoding="utf-8"))
        check(adopted_state["processes"]["studio"]["managed"] is False, "adopted Studio was not marked unmanaged")
        check(launcher_c.down("delta") == 0, "down after unowned reuse failed")
        check(controller_c.is_live(manual_studio, "studio"), "down terminated an adopted unowned Studio")

        # A parseable .rbxl.lock owned by a dead PID is treated as stale rather than as a live Studio.
        repo_lock = temp_root / "repo-lock"
        launcher_l, _controller_l, runner_l, _lines_l = make_launcher(repo_lock, ["theta"])
        lock_rbxl = repo_lock / "build" / "theta.rbxl"
        lock_rbxl.parent.mkdir(parents=True)
        stale_lock = Path(str(lock_rbxl) + ".lock")
        stale_lock.write_text("999999\nRobloxStudioBeta\nMACHINE\nGUID\n", encoding="utf-8")
        check(launcher_l.up("theta") == 0, "stale .rbxl.lock blocked startup")
        check(stale_lock.exists(), "stale adjacent .rbxl.lock was removed instead of retained as evidence")
        check(any(event[0] == "run" and event[1][:2] == ["rojo", "build"] for event in runner_l), "stale .rbxl.lock prevented the build plan")

        # Missing dependency/generated inputs trigger the repository setup command before rojo build.
        repo_d = temp_root / "repo-d"
        launcher_d, _controller_d, runner_d, _lines_d = make_launcher(repo_d, ["epsilon"])
        project_json = repo_d / "games" / "epsilon" / "default.project.json"
        document = json.loads(project_json.read_text(encoding="utf-8"))
        document["tree"]["ReplicatedStorage"] = {"Packages": {"$path": "Packages"}}
        project_json.write_text(json.dumps(document), encoding="utf-8")
        network_dir = repo_d / "games" / "epsilon" / "network"
        network_dir.mkdir(parents=True)
        (network_dir / "epsilon.blink").write_text(
            'option ServerOutput = "../src/shared/generated/EpsilonNetworkServer.luau"\n',
            encoding="utf-8",
        )
        check(any(path.name == "EpsilonNetworkServer.luau" for path in missing_project_paths(project_json)), "missing Blink output was not detected")
        check(launcher_d.up("epsilon") == 0, "missing dependency up failed")
        run_commands = [event[1] for event in runner_d]
        check(any(command == ["mise", "run", "build", "epsilon"] for command in run_commands), "mise setup did not run for missing inputs")
        check(not any(command[:2] == ["rojo", "build"] for command in run_commands), "missing-input fallback was followed by a duplicate direct rojo build")

        # A failed first session save still rolls back the freshly started rojo process.
        repo_save = temp_root / "repo-save"
        launcher_save, controller_save, _runner_save, _lines_save = make_launcher(repo_save, ["savefail"])
        original_save = launcher_save.store.save
        save_failure_armed = {"value": True}

        def flaky_save(project: str, data: dict[str, Any]) -> None:
            if save_failure_armed["value"]:
                save_failure_armed["value"] = False
                raise OSError("simulated session save failure")
            original_save(project, data)

        launcher_save.store.save = flaky_save  # type: ignore[method-assign]
        try:
            launcher_save.up("savefail")
        except OSError:
            pass
        else:
            raise AssertionError("simulated session save failure unexpectedly succeeded")
        save_rojo_pid = next(event[2] for event in controller_save.events if event[0] == "start" and event[1] == "rojo")
        save_rojo_identity = controller_save.identity(save_rojo_pid)
        check(save_rojo_identity is None, "save failure rollback leaked the freshly started rojo process")
        check(any(event[0] == "terminate" and event[1] == save_rojo_pid for event in controller_save.events), "save failure rollback did not terminate fresh rojo")
        check(not launcher_save.store.session_path("savefail").exists(), "save failure rollback left a partial session file")

        # A backend termination failure is fatal to down and leaves the session JSON in place.
        repo_term = temp_root / "repo-term"
        launcher_t, controller_t, _runner_t, _lines_t = make_launcher(repo_term, ["term"])
        check(launcher_t.up("term") == 0, "setup for termination failure test failed")
        term_state = json.loads(launcher_t.store.session_path("term").read_text(encoding="utf-8"))
        term_rojo = ProcessIdentity.from_json(term_state["processes"]["rojo"])
        check(term_rojo is not None, "termination failure fixture lacks rojo identity")
        controller_t.fail_terminate_pids.add(term_rojo.pid)
        try:
            launcher_t.down("term")
        except LauncherError as exc:
            check("failed to stop managed rojo" in exc.reason, "termination failure did not produce a checked-stop error")
        else:
            raise AssertionError("down unexpectedly succeeded despite backend termination failure")
        check(launcher_t.store.session_path("term").is_file(), "termination failure removed the session JSON")
        check(controller_t.is_live(term_rojo, "rojo"), "termination failure fixture killed the unfailable rojo process")

        # A listener owned by another pid is never accepted as idempotent or reusable readiness.
        repo_mismatch = temp_root / "repo-mismatch"
        launcher_m, controller_m, _runner_m, _lines_m = make_launcher(repo_mismatch, ["mismatch"])
        check(launcher_m.up("mismatch") == 0, "setup for port-owner mismatch failed")
        mismatch_state = json.loads(launcher_m.store.session_path("mismatch").read_text(encoding="utf-8"))
        managed_rojo = ProcessIdentity.from_json(mismatch_state["processes"]["rojo"])
        external_rojo = controller_m.add_manual(["rojo", "serve", "external.project.json", "--port", str(DEFAULT_ROJO_PORT)], "rojo")
        controller_m.ports[DEFAULT_ROJO_PORT] = external_rojo.pid
        rojo_starts_before = sum(1 for event in controller_m.events if event[0] == "start" and event[1] == "rojo")
        for kwargs in ({}, {"dry_run": True}):
            try:
                launcher_m.up("mismatch", **kwargs)
            except LauncherError as exc:
                check("unmanaged process" in exc.reason, "port-owner mismatch was not rejected")
            else:
                raise AssertionError("port-owner mismatch was accepted")
        check(sum(1 for event in controller_m.events if event[0] == "start" and event[1] == "rojo") == rojo_starts_before, "port-owner mismatch started a duplicate rojo")
        check(managed_rojo is not None and controller_m.is_live(managed_rojo, "rojo"), "port-owner mismatch killed the original managed rojo")

        # --switch validates --no-build before tearing down the healthy old session.
        repo_switch_safe = temp_root / "repo-switch-safe"
        launcher_w, controller_w, _runner_w, _lines_w = make_launcher(repo_switch_safe, ["old", "new"])
        check(launcher_w.up("old") == 0, "setup for safe --switch validation failed")
        old_state = json.loads(launcher_w.store.session_path("old").read_text(encoding="utf-8"))
        old_rojo = ProcessIdentity.from_json(old_state["processes"]["rojo"])
        terminations_before = sum(1 for event in controller_w.events if event[0] == "terminate")
        closes_before = sum(1 for event in controller_w.events if event[0] == "close-studio")
        try:
            launcher_w.up("new", switch=True, no_build=True)
        except LauncherError as exc:
            check("--no-build" in exc.reason, "safe --switch fixture did not reach --no-build validation")
        else:
            raise AssertionError("--switch --no-build with a missing rbxl unexpectedly succeeded")
        check(launcher_w.store.session_path("old").is_file(), "invalid --switch candidate removed the old session")
        check(old_rojo is not None and controller_w.is_live(old_rojo, "rojo"), "invalid --switch candidate stopped the old rojo")
        check(sum(1 for event in controller_w.events if event[0] == "terminate") == terminations_before, "invalid --switch candidate terminated backend processes")
        check(sum(1 for event in controller_w.events if event[0] == "close-studio") == closes_before, "invalid --switch candidate closed the old Studio")

        # Dry-run shows the build/serve/open order without starting anything and does not claim plugin sync.
        repo_dry = temp_root / "repo-dry"
        launcher_dry, _controller_dry, _runner_dry, lines_dry = make_launcher(repo_dry, ["dry"])
        check(launcher_dry.up("dry", dry_run=True) == 0, "fresh dry-run failed")
        build_line = next(i for i, line in enumerate(lines_dry) if line.startswith("dry-run: build rojo build"))
        serve_line = next(i for i, line in enumerate(lines_dry) if line.startswith("dry-run: start first rojo serve"))
        open_line = next(i for i, line in enumerate(lines_dry) if line.startswith("dry-run: launch after rojo"))
        check(build_line < serve_line < open_line, "dry-run did not show build, serve and Studio open in order")
        check(any("confirm the Rojo plugin connection" in line and "does not prove actual sync" in line for line in lines_dry), "dry-run did not require separate plugin confirmation")

        # Dry-run mirrors missing-file validation for --no-build and capture.
        try:
            launcher_dry.up("dry", dry_run=True, no_build=True)
        except LauncherError as exc:
            check("--no-build" in exc.reason, "dry-run did not mirror --no-build missing-file validation")
        else:
            raise AssertionError("dry-run accepted --no-build without an rbxl")
        (repo_dry / "scripts" / "obs_capture_bridge.py").unlink()
        try:
            launcher_dry.up("dry", dry_run=True, with_capture=True)
        except LauncherError as exc:
            check("obs_capture_bridge.py does not exist" in exc.reason, "dry-run did not mirror missing capture-script validation")
        else:
            raise AssertionError("dry-run accepted --with-capture without the bridge script")

        # Dry-run rejects ambiguous unowned Studio identity instead of guessing.
        repo_multi = temp_root / "repo-multi"
        launcher_multi, controller_multi, _runner_multi, _lines_multi = make_launcher(repo_multi, ["multi"])
        multi_rbxl = repo_multi / "build" / "multi.rbxl"
        multi_rbxl.parent.mkdir(parents=True)
        multi_rbxl.write_bytes(b"existing")
        controller_multi.add_manual(["C:/Studio/RobloxStudioBeta.exe", str(multi_rbxl)], "studio")
        controller_multi.add_manual(["C:/Studio/RobloxStudioBeta.exe", str(multi_rbxl)], "studio")
        try:
            launcher_multi.up("multi", dry_run=True)
        except LauncherError as exc:
            check("multiple live Studio processes" in exc.reason, "dry-run did not reject ambiguous Studio identity")
        else:
            raise AssertionError("dry-run accepted ambiguous Studio identity")

        # Dry-run mirrors idempotency by reporting the early return rather than planning duplicate work.
        repo_idem = temp_root / "repo-idem"
        launcher_idem, _controller_idem, _runner_idem, lines_idem = make_launcher(repo_idem, ["idem"])
        check(launcher_idem.up("idem") == 0, "setup for dry-run idempotency failed")
        lines_idem.clear()
        check(launcher_idem.up("idem", dry_run=True) == 0, "idempotent dry-run failed")
        check(any("already up" in line for line in lines_idem), "idempotent dry-run did not report the existing session")
        check(not any(line.startswith("dry-run: build ") for line in lines_idem), "idempotent dry-run planned a duplicate build")

        # Missing dependency/generated inputs are shown as the setup/build step in dry-run output.
        repo_dry_missing = temp_root / "repo-dry-missing"
        launcher_dm, _controller_dm, _runner_dm, lines_dm = make_launcher(repo_dry_missing, ["drymissing"])
        project_dm = repo_dry_missing / "games" / "drymissing" / "default.project.json"
        document_dm = json.loads(project_dm.read_text(encoding="utf-8"))
        document_dm["tree"]["ReplicatedStorage"] = {"Packages": {"$path": "Packages"}}
        project_dm.write_text(json.dumps(document_dm), encoding="utf-8")
        check(launcher_dm.up("drymissing", dry_run=True) == 0, "missing-input dry-run failed")
        check(any("setup/build because inputs are missing" in line for line in lines_dm), "missing-input dry-run did not show the setup/build step")

        # Validation errors list valid projects rather than hard-coding one.
        try:
            require_project(repo_a, "unknown_game")
        except LauncherError as exc:
            check("alpha" in (exc.expect or "") and "beta" in (exc.expect or ""), "unknown project guidance did not list valid projects")
        else:
            raise AssertionError("unknown project unexpectedly validated")

    print(f"studio_launcher self-test: PASS ({checks} checks)")
    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Launch Roblox Studio only after rojo serve is ready.")
    parser.add_argument("--self-test", action="store_true", help="run isolated fake-process tests and exit")
    subparsers = parser.add_subparsers(dest="command")

    up = subparsers.add_parser("up", help="build, start rojo, optionally start capture, then open Studio")
    up.add_argument("project", nargs="?", help="games/<project> containing default.project.json")
    up.add_argument("--port", type=int, default=DEFAULT_ROJO_PORT, help=f"rojo port (default: {DEFAULT_ROJO_PORT})")
    up.add_argument("--capture-port", type=int, default=None, help=f"capture bridge port (default: CAPTURE_BRIDGE_PORT or {DEFAULT_CAPTURE_PORT})")
    up.add_argument("--with-capture", action="store_true", help="start/reuse the OBS capture bridge")
    up.add_argument("--no-build", action="store_true", help="use the existing build/<project>.rbxl")
    up.add_argument("--switch", action="store_true", help="explicitly stop another managed session owning the requested port")
    up.add_argument("--dry-run", action="store_true", help="print the validated launch plan without building or starting processes")

    down = subparsers.add_parser("down", help="stop managed launcher processes")
    down.add_argument("project", nargs="?", help="session project; optional when exactly one session exists")
    down.add_argument("--all", action="store_true", help="stop all recorded launcher sessions")
    down.add_argument("--keep-studio", action="store_true", help="stop rojo/capture but leave Studio running")

    subparsers.add_parser("status", help="show projects and recorded session health")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.self_test:
        return self_test()
    if not args.command:
        raise SystemExit("Reason: no subcommand was specified.\nExpect: use up, down, status, or --self-test.\nFix: uv run scripts/studio_launcher.py status")
    repo_root = Path(__file__).resolve().parents[1]
    launcher = StudioLauncher(repo_root)
    try:
        if args.command == "up":
            capture_port = configured_capture_port(args.capture_port)
            return launcher.up(
                args.project,
                port=args.port,
                capture_port=capture_port,
                with_capture=args.with_capture,
                no_build=args.no_build,
                switch=args.switch,
                dry_run=args.dry_run,
            )
        if args.command == "down":
            return launcher.down(args.project, all_projects=args.all, keep_studio=args.keep_studio)
        if args.command == "status":
            return launcher.status()
    except LauncherError as exc:
        print(error_text(exc), file=sys.stderr)
        return 1
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
