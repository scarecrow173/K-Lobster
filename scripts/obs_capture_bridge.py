# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "obsws-python==1.8.1",
#   "python-dotenv>=1.0.1",
#   "pillow>=11",
# ]
# ///
"""Loopback-only OBS WebSocket v5 recording bridge."""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

from capture_media import MediaError, media_tool

BRIDGE_HOST = "127.0.0.1"
DEFAULT_BRIDGE_PORT = 18765
MAX_JSON_BYTES = 16 * 1024
SCENE_ID_RE = re.compile(r"^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$")
GAME_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
SUFFIX_RE = re.compile(r"^\.[A-Za-z0-9]{1,8}$")
CROP_RE = re.compile(r"^[1-9][0-9]*:[1-9][0-9]*:[0-9]+:[0-9]+$")
ALLOWED_MODES = {"cinematic", "debug"}
FINALIZATION_TIMEOUT_SECONDS = 7.0
DURATION_TOLERANCE_SECONDS = 0.15
STABLE_WINDOW_SECONDS = 0.20


class BridgeError(Exception):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message


@dataclass
class CaptureSession:
    request_id: str
    id_was_supplied: bool
    game: str
    scene_id: str
    mode: str
    crop: str | None
    started_monotonic: float
    started_wall: datetime


@dataclass
class FinalizedOutput:
    duration: float
    size_bytes: int
    fingerprint: tuple[int, int, int, int]


@dataclass
class StoredOutput:
    path: Path
    size_bytes: int


class ObsClient:
    def __init__(self, host: str, port: int, password: str, dry_run: bool = False):
        self.host = host
        self.port = port
        self.password = password
        self.dry_run = dry_run
        self._client: Any = None
        self._dry_active = False
        self._dry_started = 0.0
        self._dry_temp: tempfile.TemporaryDirectory[str] | None = None
        self.last_output_path: Path | None = None
        self.report_inactive = False

    def probe(self) -> bool:
        if self.dry_run:
            return True
        try:
            self.get_record_status()
            return True
        except BridgeError:
            return False

    def get_record_status(self) -> dict[str, Any]:
        if self.dry_run:
            active = self._dry_active and not self.report_inactive
            duration = int((time.monotonic() - self._dry_started) * 1000) if self._dry_active else 0
            return {"outputActive": active, "outputPaused": False, "outputDuration": duration, "outputBytes": 0}
        return self._request("GetRecordStatus")

    def set_current_program_scene(self, scene_name: str) -> None:
        if not self.dry_run:
            self._request("SetCurrentProgramScene", {"sceneName": scene_name})

    def start_record(self) -> None:
        if self.dry_run:
            if self._dry_active:
                raise BridgeError(409, "obs_already_recording", "OBS recording is already active")
            self._dry_active = True
            self._dry_started = time.monotonic()
            return
        self._request("StartRecord")

    def stop_record(self) -> dict[str, Any]:
        if self.dry_run:
            if not self._dry_active:
                raise BridgeError(409, "obs_not_recording", "OBS recording is not active")
            if self._dry_temp is None:
                self._dry_temp = tempfile.TemporaryDirectory(prefix="obs-bridge-dry-")
            output = Path(self._dry_temp.name) / f"dry-run-{uuid.uuid4().hex}.mp4"
            output.write_bytes(b"K-Lobster dry-run recording\n" + str(time.time_ns()).encode("ascii"))
            self._dry_active = False
            self.report_inactive = False
            self.last_output_path = output
            return {"outputPath": str(output)}
        return self._request("StopRecord")

    def close(self) -> None:
        client, self._client = self._client, None
        if client is not None:
            for close in (lambda: client.disconnect(), lambda: client.base_client.ws.close()):
                try:
                    close()
                    break
                except Exception:
                    pass
        if self._dry_temp is not None:
            self._dry_temp.cleanup()
            self._dry_temp = None

    def _ensure_client(self) -> Any:
        if self._client is not None:
            return self._client
        try:
            import obsws_python as obs

            self._client = obs.ReqClient(host=self.host, port=self.port, password=self.password, timeout=3.0)
            return self._client
        except Exception as exc:
            raise BridgeError(503, "obs_unavailable", "OBS WebSocket is unavailable") from exc

    def _request(self, request_type: str, payload: dict[str, Any] | None = None) -> dict[str, Any]:
        client = self._ensure_client()
        try:
            response = client.send(request_type, payload, raw=True)
            return response if isinstance(response, dict) else {}
        except Exception as exc:
            self.close()
            raise BridgeError(502, "obs_request_failed", f"{request_type} failed") from exc


class CaptureBridge:
    def __init__(
        self,
        repo_root: Path,
        obs: ObsClient,
        capture_root: Path | None = None,
        settle_margin: float = 0.25,
        confirm_timeout: float = 2.0,
        finalization_timeout: float = FINALIZATION_TIMEOUT_SECONDS,
        preflight_checker: Callable[[Callable[..., dict[str, Any]], str], dict[str, Any]] | None = None,
        ffprobe_runner: Callable[[Path, float], float | None] | None = None,
        commit_provider: Callable[[], str] | None = None,
    ):
        self.repo_root = repo_root.resolve()
        self.capture_root = (capture_root or self.repo_root / "captures").resolve()
        self.obs = obs
        self.settle_margin = max(0.0, settle_margin)
        self.confirm_timeout = max(0.05, confirm_timeout)
        self.finalization_timeout = min(max(0.05, finalization_timeout), FINALIZATION_TIMEOUT_SECONDS)
        self.preflight_checker = preflight_checker
        self.ffprobe_runner = ffprobe_runner or self._probe_video_duration
        self.commit_provider = commit_provider or self._git_commit
        self._lock = threading.RLock()
        self._session: CaptureSession | None = None

    def health(self) -> dict[str, Any]:
        with self._lock:
            return {"ok": True, "connected": self.obs.probe(), "dryRun": self.obs.dry_run}

    def start(self, payload: dict[str, Any]) -> dict[str, Any]:
        game = self._validated_name(payload, "game", GAME_RE)
        scene_id = self._validated_name(payload, "sceneId", SCENE_ID_RE)
        scene_name = payload.get("sceneName")
        if scene_name is not None and (not isinstance(scene_name, str) or not scene_name.strip()):
            raise BridgeError(400, "invalid_scene_name", "sceneName must be a non-empty string when provided")
        mode = payload.get("mode", "cinematic")
        if not isinstance(mode, str) or mode not in ALLOWED_MODES:
            raise BridgeError(400, "invalid_mode", "mode must be cinematic or debug")
        supplied_id = self._validated_request_id(payload.get("requestId"))

        with self._lock:
            if self._session is not None:
                raise BridgeError(409, "capture_already_active", "another bridge-owned capture is already active")
            if self.obs.get_record_status().get("outputActive"):
                raise BridgeError(409, "obs_already_recording", "OBS is already recording outside this bridge")

            start_invoked = False
            try:
                if scene_name is not None:
                    self.obs.set_current_program_scene(scene_name.strip())
                crop = self._run_capture_preflight(game) if not self.obs.dry_run else None
                try:
                    self.obs.start_record()
                except Exception as exc:
                    if self._output_active_best_effort():
                        raise BridgeError(
                            502,
                            "start_unconfirmed",
                            "StartRecord was not acknowledged; check OBS for an active recording before retrying",
                        ) from exc
                    raise
                start_invoked = True
                self._wait_until_recording()
            except Exception:
                if start_invoked:
                    try:
                        self.obs.stop_record()
                    except Exception:
                        pass
                raise

            request_id = supplied_id or uuid.uuid4().hex
            self._session = CaptureSession(
                request_id=request_id,
                id_was_supplied=supplied_id is not None,
                game=game,
                scene_id=scene_id,
                mode=mode,
                crop=crop,
                started_monotonic=time.monotonic(),
                started_wall=datetime.now(),
            )
            time.sleep(self.settle_margin)
            return {"ok": True, "requestId": request_id, "recording": True, "dryRun": self.obs.dry_run}

    def stop(self, payload: dict[str, Any]) -> dict[str, Any]:
        supplied_id = self._validated_request_id(payload.get("requestId"))
        with self._lock:
            session = self._session
            if session is None:
                raise BridgeError(409, "no_active_capture", "no bridge-owned capture is active")
            if session.id_was_supplied and supplied_id is None:
                raise BridgeError(400, "request_id_required", "record/stop requires the requestId supplied at record/start")
            if supplied_id is not None and supplied_id != session.request_id:
                raise BridgeError(409, "request_id_mismatch", "requestId does not own the active capture")

            status = self.obs.get_record_status()
            if not status.get("outputActive"):
                self._session = None
                raise BridgeError(409, "recording_not_active", "the bridge-owned recording is no longer active")

            obs_duration = self._duration_from_status(status) or time.monotonic() - session.started_monotonic
            try:
                response = self.obs.stop_record()
            except Exception:
                if not self._output_active_best_effort():
                    self._session = None
                raise
            self._session = None

            output_value = response.get("outputPath")
            if not isinstance(output_value, str) or not output_value.strip():
                raise BridgeError(502, "missing_output_path", "StopRecord did not return an output path")
            source = Path(output_value)
            try:
                if self.obs.dry_run:
                    self._wait_until_file_ready(source)
                    finalized = FinalizedOutput(
                        duration=max(0.0, obs_duration),
                        size_bytes=source.stat().st_size,
                        fingerprint=self._source_fingerprint(source),
                    )
                else:
                    finalized = self._wait_until_output_finalized(source, obs_duration)
                stored = self._copy_output(source, session, finalized, obs_duration)
                output_path = self._repo_relative(stored.path)
            except Exception:
                print(
                    "capture bridge could not store the OBS recording; "
                    f"original OBS output preserved at {source}. "
                    f"Export it directly with: mise run capture:export -- \"{source}\"",
                    file=sys.stderr,
                )
                raise
            return {
                "ok": True,
                "requestId": session.request_id,
                "outputPath": output_path,
                "sizeBytes": stored.size_bytes,
                "duration": max(0.0, finalized.duration),
                "obsDuration": max(0.0, obs_duration),
                "dryRun": self.obs.dry_run,
            }

    @staticmethod
    def _validated_name(payload: dict[str, Any], key: str, pattern: re.Pattern[str]) -> str:
        value = payload.get(key)
        if not isinstance(value, str) or not pattern.fullmatch(value):
            raise BridgeError(400, f"invalid_{key}", f"{key} must be a safe capture path component")
        return value

    @staticmethod
    def _validated_request_id(value: Any) -> str | None:
        if value is None:
            return None
        if not isinstance(value, str) or not value or len(value) > 128 or any(ord(ch) < 32 for ch in value):
            raise BridgeError(400, "invalid_request_id", "requestId must be a non-empty string of at most 128 characters")
        return value

    def _wait_until_recording(self) -> None:
        deadline = time.monotonic() + self.confirm_timeout
        while time.monotonic() < deadline:
            if self.obs.get_record_status().get("outputActive"):
                return
            time.sleep(0.02)
        raise BridgeError(502, "record_start_unconfirmed", "OBS did not confirm recording state")

    def _output_active_best_effort(self) -> bool:
        try:
            return bool(self.obs.get_record_status().get("outputActive"))
        except Exception:
            return False

    @staticmethod
    def _duration_from_status(status: dict[str, Any]) -> float:
        value = status.get("outputDuration")
        return float(value) / 1000.0 if isinstance(value, (int, float)) and math.isfinite(value) and value > 0 else 0.0

    @staticmethod
    def _wait_until_file_ready(path: Path, timeout: float = 3.0) -> None:
        deadline = time.monotonic() + timeout
        last_size: int | None = None
        while time.monotonic() < deadline:
            try:
                size = path.stat().st_size
            except OSError:
                size = None
            if size is not None and size == last_size:
                if size > 0:
                    return
                raise BridgeError(502, "output_empty", "recorded output was empty")
            last_size = size
            time.sleep(0.05)
        raise BridgeError(502, "output_not_ready", "recorded output did not appear or stabilize")

    def _run_capture_preflight(self, game: str) -> str | None:
        checker = self.preflight_checker
        if checker is None:
            try:
                from capture_doctor import check_target
            except Exception as exc:
                raise BridgeError(503, "capture_preflight_unavailable", "capture target preflight is unavailable") from exc
            checker = check_target
        try:
            result = checker(self.obs._request, game)
        except BridgeError:
            raise
        except Exception as exc:
            raise BridgeError(502, "capture_preflight_error", "capture target preflight failed") from exc
        if not isinstance(result, dict):
            raise BridgeError(502, "capture_preflight_invalid", "capture target preflight returned an invalid result")
        if result.get("ok") is not True:
            raise BridgeError(422, "capture_preflight_failed", "capture target preflight failed; run mise run capture:doctor locally")
        crop = result.get("crop")
        return crop if isinstance(crop, str) and CROP_RE.fullmatch(crop) else None

    def _wait_until_output_finalized(self, source: Path, expected_duration: float) -> FinalizedOutput:
        deadline = time.monotonic() + self.finalization_timeout
        inactive = False
        last_fingerprint: tuple[int, int, int, int] | None = None
        stable_since = 0.0
        while time.monotonic() < deadline:
            if not inactive:
                try:
                    active = self.obs.get_record_status().get("outputActive") is not False
                except Exception:
                    active = True
                if active:
                    time.sleep(0.05)
                    continue
                inactive = True

            try:
                stat = source.stat()
                if stat.st_size <= 0:
                    raise OSError("empty output")
                fingerprint = self._fingerprint_from_stat(stat)
            except OSError:
                last_fingerprint = None
                time.sleep(0.05)
                continue

            now = time.monotonic()
            stable = True
            if self._requires_stable_window():
                if fingerprint != last_fingerprint:
                    last_fingerprint = fingerprint
                    stable_since = now
                    stable = False
                else:
                    stable = now - stable_since >= STABLE_WINDOW_SECONDS

            if stable and self._file_available_without_writer(source):
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                duration = self.ffprobe_runner(source, min(1.5, remaining))
                if (
                    duration is not None
                    and math.isfinite(duration)
                    and duration > 0
                    and duration + DURATION_TOLERANCE_SECONDS >= expected_duration
                ):
                    try:
                        after_stat = source.stat()
                        after_fingerprint = self._fingerprint_from_stat(after_stat)
                    except OSError:
                        time.sleep(0.05)
                        continue
                    if after_fingerprint == fingerprint and self._file_available_without_writer(source):
                        return FinalizedOutput(float(duration), after_stat.st_size, after_fingerprint)
            time.sleep(0.05)
        raise BridgeError(
            502,
            "output_finalization_timeout",
            f"recorded output did not finalize within {self.finalization_timeout:.1f} seconds",
        )

    @staticmethod
    def _requires_stable_window() -> bool:
        return os.name != "nt"

    @staticmethod
    def _file_available_without_writer(path: Path) -> bool:
        if os.name != "nt":
            try:
                with path.open("rb"):
                    return True
            except OSError:
                return False

        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        create_file = kernel32.CreateFileW
        create_file.argtypes = [
            wintypes.LPCWSTR,
            wintypes.DWORD,
            wintypes.DWORD,
            ctypes.c_void_p,
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.HANDLE,
        ]
        create_file.restype = wintypes.HANDLE
        close_handle = kernel32.CloseHandle
        close_handle.argtypes = [wintypes.HANDLE]
        close_handle.restype = wintypes.BOOL

        generic_read = 0x80000000
        file_share_read = 0x00000001
        open_existing = 3
        file_attribute_normal = 0x80
        handle = create_file(str(path), generic_read, file_share_read, None, open_existing, file_attribute_normal, None)
        invalid_handle = ctypes.c_void_p(-1).value
        if handle is None or handle == invalid_handle:
            return False
        close_handle(handle)
        return True

    @staticmethod
    def _probe_video_duration(path: Path, timeout: float) -> float | None:
        try:
            ffprobe = media_tool("ffprobe")
            completed = subprocess.run(
                [
                    ffprobe,
                    "-v",
                    "error",
                    "-select_streams",
                    "v:0",
                    "-show_entries",
                    "stream=codec_type,duration:format=duration",
                    "-of",
                    "json",
                    str(path),
                ],
                capture_output=True,
                text=True,
                timeout=max(0.05, timeout),
                check=False,
            )
        except (OSError, subprocess.SubprocessError, MediaError):
            return None
        if completed.returncode != 0:
            return None
        try:
            parsed = json.loads(completed.stdout)
        except json.JSONDecodeError:
            return None
        streams = parsed.get("streams")
        if not isinstance(streams, list) or not streams:
            return None
        stream = streams[0]
        if not isinstance(stream, dict) or stream.get("codec_type") != "video":
            return None

        def positive_duration(value: Any) -> float | None:
            try:
                duration = float(value)
            except (TypeError, ValueError):
                return None
            return duration if math.isfinite(duration) and duration > 0 else None

        stream_duration = positive_duration(stream.get("duration"))
        if stream_duration is not None:
            return stream_duration
        metadata = parsed.get("format")
        return positive_duration(metadata.get("duration")) if isinstance(metadata, dict) else None

    def _git_commit(self) -> str:
        try:
            completed = subprocess.run(
                ["git", "rev-parse", "HEAD"],
                cwd=self.repo_root,
                capture_output=True,
                text=True,
                timeout=2,
                check=False,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise BridgeError(500, "commit_unavailable", "git commit is unavailable") from exc
        commit = completed.stdout.strip().lower()
        if completed.returncode != 0 or not re.fullmatch(r"[0-9a-f]{40}", commit):
            raise BridgeError(500, "commit_unavailable", "git commit is unavailable")
        return commit

    @staticmethod
    def _fingerprint_from_stat(stat: os.stat_result) -> tuple[int, int, int, int]:
        return (
            int(stat.st_size),
            int(stat.st_mtime_ns),
            int(getattr(stat, "st_ino", 0) or 0),
            int(getattr(stat, "st_dev", 0) or 0),
        )

    @classmethod
    def _source_fingerprint(cls, path: Path) -> tuple[int, int, int, int]:
        return cls._fingerprint_from_stat(path.stat())

    def _copy_output(self, source: Path, session: CaptureSession, finalized: FinalizedOutput, obs_duration: float) -> StoredOutput:
        try:
            before = self._source_fingerprint(source)
        except OSError as exc:
            raise BridgeError(502, "output_not_ready", "recorded output is not readable") from exc
        if before != finalized.fingerprint:
            raise BridgeError(502, "output_changed", "recorded output changed before copying")

        game_dir = self.capture_root / session.game
        try:
            game_dir.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            raise BridgeError(500, "copy_failed", "failed to prepare capture directory") from exc
        suffix = source.suffix.lower() if SUFFIX_RE.fullmatch(source.suffix) else ".mp4"
        stamp = session.started_wall.strftime("%Y%m%d_%H%M%S")
        capture_dir: Path | None = None
        for attempt in range(100):
            discriminator = "" if attempt == 0 else f"_{attempt + 1}"
            candidate = game_dir / f"{session.scene_id}_{stamp}{discriminator}"
            try:
                candidate.mkdir()
                capture_dir = candidate
                break
            except FileExistsError:
                continue
            except OSError as exc:
                raise BridgeError(500, "copy_failed", "failed to allocate a unique capture directory") from exc
        if capture_dir is None:
            raise BridgeError(500, "copy_failed", "could not allocate a unique capture directory")

        destination = capture_dir / f"original{suffix}"
        metadata_path = capture_dir / "metadata.json"
        output_created = False
        metadata_created = False
        try:
            with source.open("rb") as src:
                with destination.open("xb") as dst:
                    output_created = True
                    shutil.copyfileobj(src, dst)
            after = self._source_fingerprint(source)
            if after != before:
                raise BridgeError(502, "output_changed", "recorded output changed while copying")
            shutil.copystat(source, destination)
            size_bytes = destination.stat().st_size
            if size_bytes != before[0]:
                raise BridgeError(502, "output_changed", "copied output size does not match the finalized source")

            output_path = self._repo_relative(destination)
            commit = self.commit_provider()
            if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
                raise BridgeError(500, "commit_unavailable", "git commit is unavailable")
            metadata: dict[str, Any] = {
                "game": session.game,
                "sceneId": session.scene_id,
                "mode": session.mode,
                "commit": commit,
                "duration": max(0.0, finalized.duration),
                "obsDuration": max(0.0, obs_duration),
                "sizeBytes": size_bytes,
                "dryRun": self.obs.dry_run,
                "outputPath": output_path,
            }
            if session.crop is not None:
                metadata["crop"] = session.crop
            with metadata_path.open("xb") as metadata_file:
                metadata_created = True
                metadata_file.write((json.dumps(metadata, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))
            return StoredOutput(destination, size_bytes)
        except BridgeError:
            self._discard_created_capture(capture_dir, destination.name, metadata_path.name, output_created, metadata_created)
            raise
        except Exception as exc:
            self._discard_created_capture(capture_dir, destination.name, metadata_path.name, output_created, metadata_created)
            raise BridgeError(500, "copy_failed", "failed to copy recording into captures") from exc

    @staticmethod
    def _discard_created_capture(
        capture_dir: Path,
        output_name: str,
        metadata_name: str,
        output_created: bool,
        metadata_created: bool,
    ) -> None:
        for name, created in ((output_name, output_created), (metadata_name, metadata_created)):
            if not created:
                continue
            try:
                (capture_dir / name).unlink(missing_ok=True)
            except OSError:
                pass
        try:
            capture_dir.rmdir()
        except OSError:
            pass

    def _repo_relative(self, path: Path) -> str:
        try:
            return path.resolve().relative_to(self.repo_root).as_posix()
        except ValueError as exc:
            raise BridgeError(500, "output_outside_repo", "capture output is outside the repository") from exc


class CaptureHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], bridge: CaptureBridge, verbose: bool = False):
        self.bridge = bridge
        self.verbose = verbose
        super().__init__(address, CaptureRequestHandler)


class CaptureRequestHandler(BaseHTTPRequestHandler):
    server_version = "ObsCaptureBridge/1.0"

    def log_message(self, format: str, *args: Any) -> None:
        if getattr(self.server, "verbose", False):
            super().log_message(format, *args)

    def do_GET(self) -> None:
        if urllib.parse.urlsplit(self.path).path != "/health":
            self._send_error(BridgeError(404, "not_found", "unknown endpoint"))
            return
        self._send_json(200, self.server.bridge.health())

    def do_POST(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        try:
            if path not in {"/record/start", "/record/stop"}:
                raise BridgeError(404, "not_found", "unknown endpoint")
            payload = self._read_json_object()
            result = self.server.bridge.start(payload) if path == "/record/start" else self.server.bridge.stop(payload)
            self._send_json(200, result)
        except BridgeError as exc:
            self._send_error(exc)
        except Exception:
            self._send_error(BridgeError(500, "internal_error", "unexpected bridge error"))

    def _read_json_object(self) -> dict[str, Any]:
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError as exc:
            raise BridgeError(400, "invalid_content_length", "Content-Length must be an integer") from exc
        if length < 0 or length > MAX_JSON_BYTES:
            raise BridgeError(413, "json_too_large", "JSON body is too large")
        raw = self.rfile.read(length)
        if self.headers.get("Origin") is not None or self.headers.get("Sec-Fetch-Site") not in (None, "same-origin"):
            raise BridgeError(403, "origin_not_allowed", "browser cross-origin requests are not allowed")
        media_type = (self.headers.get("Content-Type") or "").split(";", 1)[0].strip().lower()
        if media_type != "application/json":
            raise BridgeError(415, "unsupported_media_type", "POST requests require application/json")
        try:
            value = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise BridgeError(400, "invalid_json", "request body must be a JSON object") from exc
        if not isinstance(value, dict):
            raise BridgeError(400, "invalid_json", "request body must be a JSON object")
        return value

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_error(self, exc: BridgeError) -> None:
        payload = {"ok": False, "error": exc.message, "code": exc.code}
        self._send_json(exc.status, payload)


def env_int(name: str, default: int) -> int:
    raw = os.environ.get(name)
    if raw is None:
        return default
    try:
        value = int(raw)
    except ValueError:
        raise SystemExit(f"{name} must be an integer")
    if not 1 <= value <= 65535:
        raise SystemExit(f"{name} must be in range 1..65535")
    return value


def env_float(name: str, default: float) -> float:
    raw = os.environ.get(name)
    if raw is None:
        return default
    try:
        value = float(raw)
    except ValueError:
        raise SystemExit(f"{name} must be a number")
    if value < 0:
        raise SystemExit(f"{name} must be non-negative")
    return value


def http_json(
    method: str,
    port: int,
    path: str,
    payload: dict[str, Any] | None = None,
    raw_body: bytes | None = None,
    content_type: str = "application/json",
    headers: dict[str, str] | None = None,
) -> tuple[int, dict[str, Any]]:
    body = raw_body if raw_body is not None else (json.dumps(payload or {}).encode("utf-8") if method == "POST" else None)
    request_headers = dict(headers or {})
    if method == "POST":
        request_headers["Content-Type"] = content_type
    request = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=body, method=method, headers=request_headers)
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status, json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        return exc.code, json.loads(exc.read().decode("utf-8"))


def self_test(repo_root: Path) -> int:
    def check(condition: bool, message: str) -> None:
        if not condition:
            raise AssertionError(message)

    fake_commit = "0" * 40

    class ScriptedRealObs:
        dry_run = False

        def __init__(self, output_path: Path, events: list[tuple[str, Any]], duration: float = 1.25, inactive_polls: int = 0):
            self.output_path = output_path
            self.events = events
            self.duration = duration
            self.inactive_polls_remaining = inactive_polls
            self.active = False
            self.stop_requested = False

        def probe(self) -> bool:
            return True

        def get_record_status(self) -> dict[str, Any]:
            if self.active and self.stop_requested:
                if self.inactive_polls_remaining > 0:
                    self.inactive_polls_remaining -= 1
                else:
                    self.active = False
            return {
                "outputActive": self.active,
                "outputPaused": False,
                "outputDuration": int(self.duration * 1000) if self.active else 0,
                "outputBytes": 0,
            }

        def set_current_program_scene(self, scene_name: str) -> None:
            self.events.append(("scene", scene_name))

        def start_record(self) -> None:
            self.events.append(("start", None))
            self.active = True
            self.stop_requested = False

        def stop_record(self) -> dict[str, Any]:
            self.events.append(("stop", None))
            self.stop_requested = True
            return {"outputPath": str(self.output_path)}

        def close(self) -> None:
            pass

        def _request(self, request_type: str, payload: dict[str, Any] | None = None) -> dict[str, Any]:
            raise AssertionError(f"self-test attempted live OBS request: {request_type}")

    class ScriptedDurations:
        def __init__(self, early: list[float | None], final: float | None):
            self.early = list(early)
            self.final = final
            self.calls = 0

        def __call__(self, path: Path, timeout: float) -> float | None:
            del path, timeout
            self.calls += 1
            if self.early:
                return self.early.pop(0)
            return self.final

    class StableWindowBridge(CaptureBridge):
        @staticmethod
        def _requires_stable_window() -> bool:
            return True

    env_before = dict(os.environ)
    captures_dir = repo_root / "captures"
    captures_dir.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="obs-selftest-", dir=captures_dir) as temp_name:
        temp_path = Path(temp_name)
        obs = ObsClient("127.0.0.1", 4455, "", dry_run=True)
        bridge = CaptureBridge(
            repo_root,
            obs,
            capture_root=temp_path,
            settle_margin=0.01,
            confirm_timeout=0.08,
            commit_provider=lambda: fake_commit,
        )
        server = CaptureHTTPServer(("127.0.0.1", 0), bridge)
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        thread.start()
        port = server.server_address[1]
        try:
            status, health = http_json("GET", port, "/health")
            check(status == 200 and health == {"ok": True, "connected": True, "dryRun": True}, "health contract failed")

            status, malformed = http_json("POST", port, "/record/start", raw_body=b"{")
            check(status == 400 and malformed["ok"] is False and malformed["code"] == "invalid_json", "malformed JSON accepted")
            check(isinstance(malformed["error"], str), "error shape is not ok/error/code strings")
            status, wrong_type = http_json("POST", port, "/record/start", {}, content_type="text/plain")
            check(status == 415 and wrong_type["code"] == "unsupported_media_type", "wrong content type accepted")
            status, cross_origin = http_json("POST", port, "/record/start", {}, headers={"Origin": "http://evil.local"})
            check(status == 403 and cross_origin["code"] == "origin_not_allowed", "cross-origin browser request accepted")
            status, invalid_mode = http_json(
                "POST", port, "/record/start", {"game": "sandbox", "sceneId": "pv_cut01", "mode": "composite"}
            )
            check(status == 400 and invalid_mode["code"] == "invalid_mode", "unsupported capture mode accepted")

            owner_id = str(uuid.uuid4())
            start_payload = {"game": "sandbox", "sceneId": "pv_cut01", "sceneName": "Dry Run Scene", "requestId": owner_id}
            status, started = http_json("POST", port, "/record/start", start_payload)
            check(status == 200 and started["ok"] and started["requestId"] == owner_id and started["recording"], "GUID start failed")

            status, active = http_json("POST", port, "/record/start", start_payload)
            check(status == 409 and active["code"] == "capture_already_active", "already-active capture accepted")
            status, mismatch = http_json("POST", port, "/record/stop", {"requestId": str(uuid.uuid4())})
            check(status == 409 and mismatch["code"] == "request_id_mismatch", "mismatched requestId accepted")
            status, absent = http_json("POST", port, "/record/stop", {})
            check(status == 400 and absent["code"] == "request_id_required", "absent owner token accepted")
            check(obs.get_record_status()["outputActive"] is True, "refused stop signalled OBS")

            status, stopped = http_json("POST", port, "/record/stop", {"requestId": owner_id})
            check(status == 200 and stopped["ok"] and stopped["requestId"] == owner_id, "matching stop failed")
            output_path = stopped["outputPath"]
            output_parts = Path(output_path).parts
            check(
                isinstance(output_path, str)
                and output_path.startswith("captures/")
                and not Path(output_path).is_absolute()
                and ".." not in output_parts,
                "outputPath is not a safe relative capture path",
            )
            copied = repo_root / output_path
            check(copied.is_file() and copied.stat().st_size == stopped["sizeBytes"] > 0, "copied output or sizeBytes mismatch")
            check(copied.name == "original.mp4" and copied.parent.name.startswith("pv_cut01_"), "capture directory contract failed")
            check(isinstance(stopped["duration"], (int, float)) and stopped["duration"] >= 0, "duration missing")
            check(isinstance(stopped["obsDuration"], (int, float)) and stopped["obsDuration"] >= 0, "obsDuration missing")
            metadata_path = copied.parent / "metadata.json"
            check(metadata_path.is_file(), "metadata.json was not written beside original")
            metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
            check(
                metadata["game"] == "sandbox"
                and metadata["sceneId"] == "pv_cut01"
                and metadata["mode"] == "cinematic"
                and metadata["commit"] == fake_commit
                and metadata["duration"] == stopped["duration"]
                and metadata["obsDuration"] == stopped["obsDuration"]
                and metadata["sizeBytes"] == stopped["sizeBytes"]
                and metadata["dryRun"] is True
                and metadata["outputPath"] == output_path,
                "dry-run metadata contract failed",
            )
            check(not Path(metadata["outputPath"]).is_absolute() and str(temp_path) not in json.dumps(metadata), "metadata leaked a client path")
            check(obs.last_output_path is not None and obs.last_output_path.is_file(), "original recording was not preserved")
            check(obs.last_output_path.resolve() != copied.resolve(), "copy overwrote or aliased the original recording")

            status, repeated = http_json("POST", port, "/record/stop", {"requestId": owner_id})
            check(status == 409 and repeated["code"] == "no_active_capture", "inactive capture stop accepted")

            status, generated = http_json("POST", port, "/record/start", {"game": "sandbox", "sceneId": "pv_cut02"})
            check(status == 200 and isinstance(generated["requestId"], str), "start without requestId failed")
            status, no_id_stop = http_json("POST", port, "/record/stop", {})
            check(status == 200 and no_id_stop["requestId"] == generated["requestId"], "no-ID stop for generated session failed")

            obs.report_inactive = True
            status, failed_start = http_json(
                "POST", port, "/record/start", {"game": "sandbox", "sceneId": "pv_cut03", "sceneName": "Rollback Scene"}
            )
            check(status == 502 and failed_start["code"] == "record_start_unconfirmed", "unconfirmed handshake accepted")
            check(obs._dry_active is False, "failed handshake was not rolled back")
            status, recovered = http_json("POST", port, "/record/start", {"game": "sandbox", "sceneId": "pv_cut03"})
            check(status == 200 and recovered["ok"], "bridge did not recover after rollback")
            status, recovered_stop = http_json("POST", port, "/record/stop", {})
            check(status == 200 and recovered_stop["ok"], "post-rollback stop failed")

            obs.start_record()
            status, external = http_json("POST", port, "/record/start", {"game": "sandbox", "sceneId": "pv_cut04"})
            check(status == 409 and external["code"] == "obs_already_recording", "external recording adopted")
            status, external_stop = http_json("POST", port, "/record/stop", {})
            check(status == 409 and external_stop["code"] == "no_active_capture", "external recording signalled")
            check(obs.get_record_status()["outputActive"] is True, "external recording was stopped")
            obs.stop_record()
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)
            obs.close()
        check(not thread.is_alive(), "test server thread did not stop")

        collision_source = temp_path / "collision-source.mp4"
        collision_source.write_bytes(b"collision")
        collision_session = CaptureSession(
            request_id="collision",
            id_was_supplied=False,
            game="sandbox",
            scene_id="pv_cut09",
            mode="cinematic",
            crop=None,
            started_monotonic=time.monotonic(),
            started_wall=datetime(2025, 1, 2, 3, 4, 5),
        )
        collision_finalized = FinalizedOutput(1.0, collision_source.stat().st_size, bridge._source_fingerprint(collision_source))
        base_collision_dir = temp_path / "sandbox" / "pv_cut09_20250102_030405"
        base_collision_dir.mkdir(parents=True)
        Path(f"{base_collision_dir}_2").mkdir()
        collision_stored = bridge._copy_output(collision_source, collision_session, collision_finalized, 1.0)
        check(collision_stored.path.parent.name == "pv_cut09_20250102_030405_3", "exclusive capture suffix allocation failed")
        check(not (base_collision_dir / "original.mp4").exists(), "exclusive capture copy overwrote an existing directory")

        mutation_source = temp_path / "mutation-source.mp4"
        mutation_source.write_bytes(b"1234")
        mutation_session = CaptureSession(
            request_id="mutation",
            id_was_supplied=False,
            game="sandbox",
            scene_id="pv_cut10",
            mode="cinematic",
            crop=None,
            started_monotonic=time.monotonic(),
            started_wall=datetime(2025, 1, 2, 3, 4, 6),
        )
        mutation_finalized = FinalizedOutput(1.0, mutation_source.stat().st_size, bridge._source_fingerprint(mutation_source))
        original_copyfileobj = shutil.copyfileobj

        def mutating_copyfileobj(src: Any, dst: Any) -> None:
            original_copyfileobj(src, dst)
            mutation_source.write_bytes(b"12345678")

        shutil.copyfileobj = mutating_copyfileobj
        try:
            try:
                bridge._copy_output(mutation_source, mutation_session, mutation_finalized, 1.0)
                raise AssertionError("changed source was copied")
            except BridgeError as exc:
                check(exc.code == "output_changed", "changed source was not rejected")
        finally:
            shutil.copyfileobj = original_copyfileobj
        check(not any((temp_path / "sandbox").glob("pv_cut10_*")), "changed source left a capture directory")
        check(mutation_source.read_bytes() == b"12345678", "changed source was not preserved")

        real_events: list[tuple[str, Any]] = []
        real_source = temp_path / "real-source.mp4"
        real_source.write_bytes(b"x" * 128)
        real_size_before = real_source.stat().st_size
        real_obs = ScriptedRealObs(real_source, real_events, duration=1.25, inactive_polls=2)
        real_probe = ScriptedDurations([0.4, 0.8], 1.2)

        def passing_preflight(request: Callable[..., dict[str, Any]], game: str) -> dict[str, Any]:
            check(callable(request) and game == "sandbox", "preflight did not receive the OBS request callable and game")
            real_events.append(("preflight", game))
            return {"ok": True, "errors": [], "crop": "1920:1080:0:0"}

        real_bridge = StableWindowBridge(
            repo_root,
            real_obs,  # type: ignore[arg-type]
            capture_root=temp_path,
            settle_margin=0.01,
            confirm_timeout=0.08,
            finalization_timeout=1.5,
            preflight_checker=passing_preflight,
            ffprobe_runner=real_probe,
            commit_provider=lambda: fake_commit,
        )
        copy_probe_calls: list[int] = []
        original_real_copy = real_bridge._copy_output

        def copy_spy(source: Path, session: CaptureSession, finalized: FinalizedOutput, obs_duration: float) -> StoredOutput:
            copy_probe_calls.append(real_probe.calls)
            return original_real_copy(source, session, finalized, obs_duration)

        real_bridge._copy_output = copy_spy  # type: ignore[method-assign]
        real_started = real_bridge.start(
            {"game": "sandbox", "sceneId": "pv_cut05", "sceneName": "Real Scene", "mode": "debug", "requestId": "real-owner"}
        )
        check(real_started["ok"], "mocked real-mode start failed")
        check(
            [event[0] for event in real_events[:3]] == ["scene", "preflight", "start"],
            "preflight did not run after scene switch and before StartRecord",
        )
        real_stopped = real_bridge.stop({"requestId": "real-owner"})
        check(real_stopped["ok"] and real_stopped["duration"] == 1.2 and real_stopped["obsDuration"] == 1.25, "ffprobe duration was not used")
        check(copy_probe_calls == [3], "output copied before delayed ffprobe finalization despite early constant size")
        check(real_obs.inactive_polls_remaining == 0, "finalization did not wait for inactive record status")
        check(real_source.is_file() and real_source.stat().st_size == real_size_before, "real source was not preserved")
        real_output = repo_root / real_stopped["outputPath"]
        real_metadata = json.loads((real_output.parent / "metadata.json").read_text(encoding="utf-8"))
        check(
            real_output.name == "original.mp4"
            and re.fullmatch(r"pv_cut05_[0-9]{8}_[0-9]{6}", real_output.parent.name) is not None
            and real_metadata["mode"] == "debug"
            and real_metadata["crop"] == "1920:1080:0:0"
            and real_metadata["duration"] == 1.2
            and real_metadata["obsDuration"] == 1.25
            and real_metadata["sizeBytes"] == real_size_before
            and real_metadata["dryRun"] is False
            and real_metadata["commit"] == fake_commit
            and real_metadata["outputPath"] == real_stopped["outputPath"],
            "real-mode capture metadata contract failed",
        )

        timeout_events: list[tuple[str, Any]] = []
        timeout_source = temp_path / "timeout-source.mp4"
        timeout_source.write_bytes(b"z" * 128)
        timeout_obs = ScriptedRealObs(timeout_source, timeout_events, duration=1.25)
        timeout_probe = ScriptedDurations([], 0.2)
        timeout_bridge = StableWindowBridge(
            repo_root,
            timeout_obs,  # type: ignore[arg-type]
            capture_root=temp_path,
            settle_margin=0.01,
            confirm_timeout=0.08,
            finalization_timeout=0.45,
            preflight_checker=lambda request, game: {"ok": True, "errors": []},
            ffprobe_runner=timeout_probe,
            commit_provider=lambda: fake_commit,
        )
        timeout_copies: list[str] = []
        original_timeout_copy = timeout_bridge._copy_output

        def timeout_copy_spy(source: Path, session: CaptureSession, finalized: FinalizedOutput, obs_duration: float) -> StoredOutput:
            timeout_copies.append(str(source))
            return original_timeout_copy(source, session, finalized, obs_duration)

        timeout_bridge._copy_output = timeout_copy_spy  # type: ignore[method-assign]
        timeout_bridge.start({"game": "sandbox", "sceneId": "pv_cut06"})
        recovery_stderr = io.StringIO()
        try:
            with contextlib.redirect_stderr(recovery_stderr):
                timeout_bridge.stop({})
            raise AssertionError("unfinished output was copied instead of timing out")
        except BridgeError as exc:
            check(exc.code == "output_finalization_timeout", "unfinished output did not produce the finalization timeout")
        check(timeout_probe.calls > 1 and not timeout_copies, "timeout path copied or did not poll finalization")
        check(timeout_source.is_file(), "timeout path did not preserve the source")
        check(not any((temp_path / "sandbox").glob("pv_cut06_*")), "timeout path left a capture directory")
        check(timeout_bridge._session is None, "failed finalization kept bridge ownership active")
        recovery_hint = recovery_stderr.getvalue()
        check(
            "capture:export" in recovery_hint and str(timeout_source) in recovery_hint,
            "failed finalization did not print a local recovery hint",
        )

        ambiguous_events: list[tuple[str, Any]] = []
        ambiguous_source = temp_path / "ambiguous-source.mp4"
        ambiguous_source.write_bytes(b"a" * 128)
        ambiguous_obs = ScriptedRealObs(ambiguous_source, ambiguous_events)

        def ambiguous_start() -> None:
            ambiguous_events.append(("start", None))
            ambiguous_obs.active = True
            raise BridgeError(502, "obs_request_failed", "StartRecord failed")

        ambiguous_obs.start_record = ambiguous_start  # type: ignore[method-assign]
        ambiguous_bridge = CaptureBridge(
            repo_root,
            ambiguous_obs,  # type: ignore[arg-type]
            capture_root=temp_path,
            settle_margin=0.01,
            confirm_timeout=0.08,
            preflight_checker=lambda request, game: {"ok": True, "errors": []},
            ffprobe_runner=ScriptedDurations([], None),
            commit_provider=lambda: fake_commit,
        )
        try:
            ambiguous_bridge.start({"game": "sandbox", "sceneId": "pv_cut08"})
            raise AssertionError("ambiguous StartRecord failure was accepted")
        except BridgeError as exc:
            check(exc.code == "start_unconfirmed", "ambiguous StartRecord failure did not produce start_unconfirmed")
            check(
                exc.message == "StartRecord was not acknowledged; check OBS for an active recording before retrying",
                "ambiguous StartRecord message changed",
            )
        check(
            ambiguous_obs.active is True and [event[0] for event in ambiguous_events] == ["start"],
            "ambiguous StartRecord stopped the active unowned recording",
        )
        check(ambiguous_bridge._session is None, "ambiguous StartRecord kept bridge ownership active")

        fail_events: list[tuple[str, Any]] = []
        fail_source = temp_path / "preflight-source.mp4"
        fail_source.write_bytes(b"p")
        fail_obs = ScriptedRealObs(fail_source, fail_events)

        def failing_preflight(request: Callable[..., dict[str, Any]], game: str) -> dict[str, Any]:
            del request
            fail_events.append(("preflight", game))
            return {"ok": False, "errors": ["scene target missing at C:/sentinel/local-path"]}

        fail_bridge = CaptureBridge(
            repo_root,
            fail_obs,  # type: ignore[arg-type]
            capture_root=temp_path,
            settle_margin=0.01,
            confirm_timeout=0.08,
            preflight_checker=failing_preflight,
            ffprobe_runner=ScriptedDurations([], None),
            commit_provider=lambda: fake_commit,
        )
        fail_server = CaptureHTTPServer(("127.0.0.1", 0), fail_bridge)
        fail_thread = threading.Thread(target=fail_server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
        fail_thread.start()
        fail_port = fail_server.server_address[1]
        try:
            status, preflight_failed = http_json(
                "POST",
                fail_port,
                "/record/start",
                {"game": "sandbox", "sceneId": "pv_cut07", "sceneName": "Broken Scene"},
            )
        finally:
            fail_server.shutdown()
            fail_server.server_close()
            fail_thread.join(timeout=2)
        check(
            status == 422
            and preflight_failed["code"] == "capture_preflight_failed"
            and preflight_failed["error"] == "capture target preflight failed; run mise run capture:doctor locally"
            and "errors" not in preflight_failed
            and "scene target missing" not in json.dumps(preflight_failed)
            and "C:/sentinel/local-path" not in json.dumps(preflight_failed),
            "failed preflight leaked local diagnostic details",
        )
        check([event[0] for event in fail_events] == ["scene", "preflight"], "failed preflight still invoked StartRecord")

    check(not temp_path.exists(), "self-test capture directory was not cleaned up")
    check(os.environ == env_before, "self-test changed process environment")
    print(json.dumps({"ok": True, "selfTest": "passed", "checks": "http,file,ownership,rollback,metadata,finalization,cleanup"}, separators=(",", ":")))
    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Local OBS WebSocket v5 capture bridge")
    parser.add_argument("--dry-run", action="store_true", help="mock OBS and write dummy recording bytes")
    parser.add_argument("--self-test", action="store_true", help="run the isolated HTTP contract test and exit")
    parser.add_argument("--port", type=int, help=f"bridge port (default: CAPTURE_BRIDGE_PORT or {DEFAULT_BRIDGE_PORT})")
    parser.add_argument("--settle-margin", type=float, help="delay after verified record start in seconds")
    parser.add_argument("--verbose", action="store_true", help="enable HTTP request logs")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    repo_root = Path(__file__).resolve().parents[1]
    if args.self_test:
        return self_test(repo_root)

    from dotenv import load_dotenv

    load_dotenv(repo_root / ".env")
    port = args.port if args.port is not None else env_int("CAPTURE_BRIDGE_PORT", DEFAULT_BRIDGE_PORT)
    settle_margin = args.settle_margin if args.settle_margin is not None else env_float("CAPTURE_START_MARGIN_SECONDS", 0.25)
    if not 1 <= port <= 65535:
        raise SystemExit("--port must be in range 1..65535")
    obs = ObsClient(
        host=os.environ.get("OBS_WS_HOST") or "127.0.0.1",
        port=env_int("OBS_WS_PORT", 4455),
        password=os.environ.get("OBS_WS_PASSWORD") or "",
        dry_run=args.dry_run,
    )
    bridge = CaptureBridge(repo_root, obs, settle_margin=settle_margin)
    server = CaptureHTTPServer((BRIDGE_HOST, port), bridge, verbose=args.verbose)
    print(
        json.dumps(
            {"ok": True, "listening": f"{BRIDGE_HOST}:{server.server_address[1]}", "dryRun": args.dry_run, "connected": obs.probe()},
            separators=(",", ":"),
        ),
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        obs.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
