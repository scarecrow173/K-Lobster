# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "obsws-python==1.8.1",
#   "python-dotenv>=1.0.1",
# ]
# ///
"""Loopback-only OBS WebSocket v5 recording bridge."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from dataclasses import dataclass
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

BRIDGE_HOST = "127.0.0.1"
DEFAULT_BRIDGE_PORT = 18765
MAX_JSON_BYTES = 16 * 1024
SCENE_ID_RE = re.compile(r"^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$")
GAME_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
SUFFIX_RE = re.compile(r"^\.[A-Za-z0-9]{1,8}$")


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
    started_monotonic: float
    started_wall: datetime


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
    ):
        self.repo_root = repo_root.resolve()
        self.capture_root = (capture_root or self.repo_root / "captures").resolve()
        self.obs = obs
        self.settle_margin = max(0.0, settle_margin)
        self.confirm_timeout = max(0.05, confirm_timeout)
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
                self.obs.start_record()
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

            duration = self._duration_from_status(status) or time.monotonic() - session.started_monotonic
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
            self._wait_until_file_ready(source)
            destination = self._copy_output(source, session)
            return {
                "ok": True,
                "requestId": session.request_id,
                "outputPath": self._repo_relative(destination),
                "sizeBytes": destination.stat().st_size,
                "duration": round(max(0.0, duration), 3),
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
        return float(value) / 1000.0 if isinstance(value, (int, float)) and value > 0 else 0.0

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

    def _copy_output(self, source: Path, session: CaptureSession) -> Path:
        game_dir = self.capture_root / session.game
        game_dir.mkdir(parents=True, exist_ok=True)
        suffix = source.suffix if SUFFIX_RE.fullmatch(source.suffix) else ".mp4"
        stamp = session.started_wall.strftime("%Y%m%d_%H%M%S")
        for attempt in range(100):
            discriminator = "" if attempt == 0 else f"_{attempt + 1}"
            destination = game_dir / f"{session.scene_id}_{stamp}{discriminator}{suffix.lower()}"
            created = False
            try:
                with source.open("rb") as src, destination.open("xb") as dst:
                    created = True
                    shutil.copyfileobj(src, dst)
                shutil.copystat(source, destination)
                return destination
            except FileExistsError:
                continue
            except OSError as exc:
                if created:
                    try:
                        destination.unlink(missing_ok=True)
                    except OSError:
                        pass
                raise BridgeError(500, "copy_failed", "failed to copy recording into captures") from exc
        raise BridgeError(500, "copy_failed", "could not allocate a unique capture filename")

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
        self._send_json(exc.status, {"ok": False, "error": exc.message, "code": exc.code})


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

    env_before = dict(os.environ)
    captures_dir = repo_root / "captures"
    captures_dir.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="obs-selftest-", dir=captures_dir) as temp_name:
        temp_path = Path(temp_name)
        obs = ObsClient("127.0.0.1", 4455, "", dry_run=True)
        bridge = CaptureBridge(repo_root, obs, capture_root=temp_path, settle_margin=0.01, confirm_timeout=0.08)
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
            check(isinstance(stopped["duration"], (int, float)) and stopped["duration"] >= 0, "duration missing")
            check(obs.last_output_path is not None and obs.last_output_path.is_file(), "original recording was not preserved")
            check(obs.last_output_path != copied.resolve(), "copy overwrote or aliased the original recording")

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

    check(not temp_path.exists(), "self-test capture directory was not cleaned up")
    check(os.environ == env_before, "self-test changed process environment")
    print(json.dumps({"ok": True, "selfTest": "passed", "checks": "http,file,ownership,rollback,cleanup"}, separators=(",", ":")))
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
