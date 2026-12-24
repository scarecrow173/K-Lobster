"""Capture accepted primitive inputs and manage one bridge-owned recording."""
from __future__ import annotations

import json
import math
import os
import re
import tempfile
import urllib.error
import urllib.request
import uuid
from collections.abc import Callable, Mapping
from contextlib import contextmanager
from pathlib import Path
from typing import Any

OBSERVER_NAMES = frozenset(("video-capture", "input-recording", "spectator", "assessment", "metrics"))
GAME_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
SCENE_ID_RE = re.compile(r"^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$")
INPUT_ACTION_RE = re.compile(r"^[A-Za-z0-9_-]+$")
DEFAULT_BRIDGE_PORT = 18765
INPUTS_JSON = "inputs.json"
VIDEO_JSON = "video.json"


class ObserverError(RuntimeError):
    """An observer lifecycle or artifact contract failed."""


class BridgeError(ObserverError):
    """The loopback OBS capture bridge rejected or failed a request."""


class ObsBridgeClient:
    """Small JSON client for the loopback-only OBS capture bridge."""

    def __init__(self, port: int = DEFAULT_BRIDGE_PORT, timeout: float = 15.0):
        if type(port) is not int or not 1 <= port <= 65535:
            raise ValueError("capture bridge port must be an integer in the range 1..65535")
        if type(timeout) not in (int, float) or not math.isfinite(timeout) or timeout <= 0:
            raise ValueError("capture bridge timeout must be positive and finite")
        self.port = port
        self.timeout = float(timeout)
        # The bridge is unauthenticated loopback automation; never let a
        # configured proxy carry its requests away from this machine.
        self._opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def start(self, payload: Mapping[str, Any]) -> dict[str, Any]:
        return self._post("/record/start", payload)

    def stop(self, request_id: str) -> dict[str, Any]:
        return self._post("/record/stop", {"requestId": request_id})

    def _post(self, endpoint: str, payload: Mapping[str, Any]) -> dict[str, Any]:
        body = json.dumps(dict(payload), ensure_ascii=False).encode("utf-8")
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{endpoint}",
            data=body,
            method="POST",
            headers={"Content-Type": "application/json"},
        )
        try:
            with self._opener.open(request, timeout=self.timeout) as response:
                result = json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            code = "bridge_rejected"
            message = exc.reason or "capture bridge request failed"
            try:
                error = json.loads(exc.read().decode("utf-8"))
                if isinstance(error, dict):
                    code = str(error.get("code") or code)
                    message = str(error.get("error") or message)
            except (UnicodeDecodeError, json.JSONDecodeError, OSError):
                pass
            raise BridgeError(f"capture bridge {endpoint} failed ({exc.code} {code}): {message}") from exc
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as exc:
            raise BridgeError(f"capture bridge {endpoint} is unavailable on loopback port {self.port}") from exc
        if not isinstance(result, dict) or result.get("ok") is not True:
            raise BridgeError(f"capture bridge {endpoint} returned an invalid response")
        return result


def configured_bridge_port() -> int:
    raw = os.environ.get("CAPTURE_BRIDGE_PORT")
    if raw is None:
        return DEFAULT_BRIDGE_PORT
    try:
        port = int(raw)
    except ValueError as exc:
        raise ValueError("CAPTURE_BRIDGE_PORT must be an integer") from exc
    if not 1 <= port <= 65535:
        raise ValueError("CAPTURE_BRIDGE_PORT must be in the range 1..65535")
    return port


def write_json(path: Path, data: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as stream:
            json.dump(data, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
        os.replace(temporary_name, path)
    except Exception:
        try:
            os.unlink(temporary_name)
        except OSError:
            pass
        raise


def _valid_input_parts(event: Mapping[str, Any]) -> tuple[int | float, str, str]:
    at = event.get("at")
    role = event.get("role")
    action = event.get("value")
    if type(at) not in (int, float) or not math.isfinite(at):
        raise ValueError("input events require a finite numeric at")
    if not isinstance(role, str) or not role:
        raise ValueError("input events require a non-empty role")
    if not isinstance(action, str) or not INPUT_ACTION_RE.fullmatch(action):
        raise ValueError("input events require a replayable primitive value")
    return at, role, action


def accepted_input_rows(events: Any) -> list[dict[str, Any]]:
    """Return accepted primitive input rows in the result event stream order.

    A rejection consumes the nearest preceding identical input in that stream.
    The count-preserving match matters when the same primitive is retried at
    the same timestamp: one rejection never removes both attempts.
    """
    if not isinstance(events, list):
        raise ValueError("result.events must be a list")
    entries: list[dict[str, Any]] = []
    previous_at: int | float | None = None
    for event in events:
        if not isinstance(event, Mapping):
            raise ValueError("result.events entries must be objects")
        kind = event.get("kind")
        if kind not in ("input", "transportRejected"):
            continue
        key = _valid_input_parts(event)
        if kind == "input":
            at, role, action = key
            if previous_at is not None and at < previous_at:
                raise ValueError("input events must be ordered by nondecreasing time")
            previous_at = at
            entries.append({"at": at, "seat": role, "action": action, "key": key, "rejected": False})
            continue
        for candidate in reversed(entries):
            if not candidate["rejected"] and candidate["key"] == key:
                candidate["rejected"] = True
                break
    return [
        {"at": entry["at"], "seat": entry["seat"], "action": entry["action"]}
        for entry in entries
        if not entry["rejected"]
    ]


class InputRecordingObserver:
    name = "input-recording"

    def __init__(self, root: Path, trial: Mapping[str, Any]):
        variant = trial.get("variant")
        opponent = trial.get("opponent")
        if not isinstance(variant, str) or not variant:
            raise ValueError("input recording requires trial.variant")
        if opponent is not None and not isinstance(opponent, str):
            raise ValueError("input recording requires trial.opponent to be a string or null")
        self.root = root
        self.trial = trial
        self.path = root / INPUTS_JSON

    def finish(self, result: Mapping[str, Any]) -> Mapping[str, Any]:
        if not isinstance(result, Mapping):
            raise ValueError("finish(result) requires a result object")
        rows = result["acceptedInputs"] if "acceptedInputs" in result else accepted_input_rows(result.get("events"))
        data = {
            "variant": self.trial.get("variant"),
            "opponent": self.trial.get("opponent"),
            "inputs": rows,
        }
        if "recordingContext" in self.trial:
            data["context"] = self.trial["recordingContext"]
        write_json(self.path, data)
        return {"path": self.path.name, "inputs": len(rows)}


class VideoCaptureObserver:
    name = "video-capture"

    def __init__(
        self,
        game: str,
        root: Path,
        trial: Mapping[str, Any],
        bridge: Any,
        mode: str,
        scene_id: str,
        request_id_factory: Callable[[], str],
    ):
        if mode not in ("debug", "cinematic"):
            raise ValueError("video capture mode must be debug or cinematic")
        if not SCENE_ID_RE.fullmatch(scene_id):
            raise ValueError("video capture scene_id must be lower snake case")
        self.game = game
        self.root = root
        self.trial = trial
        self.bridge = bridge
        self.mode = mode
        self.scene_id = scene_id
        self.request_id_factory = request_id_factory
        self.path = root / VIDEO_JSON
        self.request_id: str | None = None
        self.recording = False

    def start(self) -> None:
        request_id = self.request_id_factory()
        if not isinstance(request_id, str) or not request_id or len(request_id) > 128 or any(ord(ch) < 32 for ch in request_id):
            raise ValueError("video capture request IDs must be non-empty printable strings of at most 128 characters")
        payload = {
            # The bridge uses this explicit game name for its OBS target
            # preflight before it invokes StartRecord.
            "game": self.game,
            "sceneId": self.scene_id,
            "mode": self.mode,
            "requestId": request_id,
        }
        response = self.bridge.start(payload)
        if not isinstance(response, Mapping) or response.get("requestId") != request_id or response.get("recording") is not True:
            raise ObserverError("capture bridge did not confirm ownership of the started recording")
        self.request_id = request_id
        self.recording = True

    def finish(self, result: Mapping[str, Any]) -> Mapping[str, Any]:
        del result
        response = self._stop()
        metadata: dict[str, Any] = dict(response)
        metadata.update(
            {
                "observer": self.name,
                "game": self.game,
                "sceneId": self.scene_id,
                "mode": self.mode,
                "variant": self.trial.get("variant"),
                "opponent": self.trial.get("opponent"),
                "trialId": self.trial.get("id"),
                "requestId": self.request_id,
            }
        )
        write_json(self.path, metadata)
        return {"path": self.path.name, "outputPath": response.get("outputPath")}

    def abort(self) -> None:
        if self.recording:
            self._stop()

    def _stop(self) -> Mapping[str, Any]:
        if not self.recording or self.request_id is None:
            raise ObserverError("video capture has no bridge-owned recording to stop")
        response = self.bridge.stop(self.request_id)
        self.recording = False
        if not isinstance(response, Mapping) or response.get("requestId") != self.request_id:
            raise ObserverError("capture bridge stopped without confirming the recording owner")
        output_path = response.get("outputPath")
        if not isinstance(output_path, str) or not output_path.strip():
            raise ObserverError("capture bridge did not return a video output path")
        return response


def observe(game, root, trial, observers, *, bridge=None, bridge_port=None, capture_mode="debug",
            scene_id="play_session", request_id_factory=None):
    if not GAME_RE.fullmatch(game) or isinstance(observers, str):
        raise ValueError("invalid game or observers")
    if set(observers) - OBSERVER_NAMES or len(set(observers)) != len(observers):
        raise ValueError("unknown or duplicate observer")
    active = []
    video = None
    if "video-capture" in observers:
        client = bridge or ObsBridgeClient(bridge_port if bridge_port is not None else configured_bridge_port())
        video = VideoCaptureObserver(game, Path(root), trial, client, capture_mode, scene_id,
                                     request_id_factory or (lambda: uuid.uuid4().hex))
        active.append(video)
    if "input-recording" in observers:
        active.append(InputRecordingObserver(Path(root), trial))
    return observation_scope(active, video)


@contextmanager
def observation_scope(active, video):
    for observer in active:
        if observer.path.exists():
            raise FileExistsError(observer.path)
    finished = False

    def finish(result):
        nonlocal finished
        if finished:
            raise ObserverError("finish(result) can be called only once")
        finished = True
        return {observer.name: observer.finish(result) for observer in active}

    if video:
        video.start()
    try:
        yield finish
        if not finished:
            raise ObserverError("finish(result) was not called inside the observation context")
    finally:
        if video and not finished:
            video.abort()
