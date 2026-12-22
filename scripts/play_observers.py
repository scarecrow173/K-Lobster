"""Composable PlaySession observers.

``observe`` scopes observer side effects around one play attempt and yields a
one-shot ``finish(result)`` finalizer.  The input recorder writes
``inputs.json``.  The video observer uses the repository's loopback OBS capture
bridge and writes trial-scoped bridge metadata to ``video.json``.

``spectator``, ``assessment`` and ``metrics`` are validated observer slots in
the session contract.  They do not produce artifacts in this module because
those behaviors need session/runtime collaborators that are outside the
observer boundary.
"""

from __future__ import annotations

import json
import math
import os
import re
import tempfile
import urllib.error
import urllib.request
import uuid
from collections.abc import Callable, Iterable, Mapping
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


def _valid_input_parts(event: Mapping[str, Any]) -> tuple[float, str, str]:
    at = event.get("at")
    role = event.get("role")
    action = event.get("value")
    if type(at) not in (int, float) or not math.isfinite(at):
        raise ValueError("input events require a finite numeric at")
    if not isinstance(role, str) or not role:
        raise ValueError("input events require a non-empty role")
    if not isinstance(action, str) or not INPUT_ACTION_RE.fullmatch(action):
        raise ValueError("input events require a replayable primitive value")
    return float(at), role, action


def accepted_input_rows(events: Any) -> list[dict[str, Any]]:
    """Return accepted primitive input rows in the result event stream order.

    A rejection consumes the nearest preceding identical input in that stream.
    The count-preserving match matters when the same primitive is retried at
    the same timestamp: one rejection never removes both attempts.
    """
    if not isinstance(events, list):
        raise ValueError("result.events must be a list")
    entries: list[dict[str, Any]] = []
    previous_at: float | None = None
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


class SessionObserver:
    name = "observer"

    def start(self) -> None:
        pass

    def finish(self, result: Mapping[str, Any]) -> Mapping[str, Any] | None:
        return None

    def abort(self) -> None:
        pass

    def artifact_paths(self) -> tuple[Path, ...]:
        return ()


class PassiveObserver(SessionObserver):
    def __init__(self, name: str):
        self.name = name


class InputRecordingObserver(SessionObserver):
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

    def artifact_paths(self) -> tuple[Path, ...]:
        return (self.path,)

    def finish(self, result: Mapping[str, Any]) -> Mapping[str, Any]:
        if not isinstance(result, Mapping):
            raise ValueError("finish(result) requires a result object")
        rows = accepted_input_rows(result.get("events"))
        data = {
            "variant": self.trial.get("variant"),
            "opponent": self.trial.get("opponent"),
            "inputs": rows,
        }
        write_json(self.path, data)
        return {"path": self.path.name, "inputs": len(rows)}


class VideoCaptureObserver(SessionObserver):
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

    def artifact_paths(self) -> tuple[Path, ...]:
        return (self.path,)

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


class Observation:
    def __init__(
        self,
        game: str,
        root: str | os.PathLike[str],
        trial: Mapping[str, Any],
        observers: Iterable[str],
        *,
        bridge: Any = None,
        bridge_port: int | None = None,
        capture_mode: str = "debug",
        scene_id: str = "play_session",
        request_id_factory: Callable[[], str] | None = None,
    ):
        if not isinstance(game, str) or not GAME_RE.fullmatch(game):
            raise ValueError("game must be a safe capture path component")
        if not isinstance(trial, Mapping):
            raise ValueError("trial must be a mapping")
        if isinstance(observers, (str, bytes)):
            raise ValueError("observers must be an iterable of observer names, not a string")
        names = list(observers)
        unknown = [name for name in names if not isinstance(name, str) or name not in OBSERVER_NAMES]
        if unknown:
            raise ValueError(f"unknown observers: {unknown}")
        if len(set(names)) != len(names):
            raise ValueError("observers must not contain duplicates")

        self.game = game
        self.root = Path(root)
        self.trial = trial
        self.names = tuple(names)
        self._entered = False
        self._closed = False
        self._finish_attempted = False
        self._started: list[SessionObserver] = []

        if "video-capture" in names and bridge is None:
            bridge = ObsBridgeClient(bridge_port if bridge_port is not None else configured_bridge_port())
        self._observers: list[SessionObserver] = []
        for name in names:
            if name == "input-recording":
                self._observers.append(InputRecordingObserver(self.root, trial))
            elif name == "video-capture":
                self._observers.append(
                    VideoCaptureObserver(
                        game,
                        self.root,
                        trial,
                        bridge,
                        capture_mode,
                        scene_id,
                        request_id_factory or (lambda: uuid.uuid4().hex),
                    )
                )
            else:
                self._observers.append(PassiveObserver(name))

    def __enter__(self) -> Callable[[Mapping[str, Any]], dict[str, Any]]:
        if self._entered:
            raise ObserverError("an observation context cannot be re-entered")
        self._entered = True
        self.root.mkdir(parents=True, exist_ok=True)
        occupied = [path for observer in self._observers for path in observer.artifact_paths() if path.exists()]
        if occupied:
            raise FileExistsError(f"observer artifact already exists: {occupied[0]}")

        try:
            for observer in self._observers:
                observer.start()
                self._started.append(observer)
        except Exception:
            for observer in reversed(self._started):
                try:
                    observer.abort()
                except Exception:
                    pass
            self._closed = True
            raise
        return self.finish

    def finish(self, result: Mapping[str, Any]) -> dict[str, Any]:
        if not self._entered or self._closed:
            raise ObserverError("finish(result) requires an active observation context")
        if self._finish_attempted:
            raise ObserverError("finish(result) may be called only once")
        self._finish_attempted = True

        artifacts: dict[str, Any] = {}
        errors: list[Exception] = []
        for observer in self._finish_order():
            try:
                artifact = observer.finish(result)
                if artifact is not None:
                    artifacts[observer.name] = dict(artifact)
            except Exception as exc:
                errors.append(exc)
                try:
                    observer.abort()
                except Exception:
                    pass
        if errors:
            if len(errors) == 1:
                raise errors[0]
            raise ExceptionGroup("multiple observers failed to finish", errors)
        return artifacts

    def _finish_order(self) -> list[SessionObserver]:
        def priority(observer: SessionObserver) -> int:
            return 0 if observer.name == "video-capture" else 1

        return sorted(self._started, key=priority)

    def __exit__(self, exc_type: Any, exc: BaseException | None, traceback: Any) -> bool:
        del traceback
        self._closed = True
        if self._finish_attempted:
            return False

        abort_errors: list[Exception] = []
        for observer in reversed(self._started):
            try:
                observer.abort()
            except Exception as abort_error:
                abort_errors.append(abort_error)
        if exc_type is not None:
            # Never hide the play failure with best-effort recording cleanup.
            if exc is not None:
                for abort_error in abort_errors:
                    exc.add_note(f"observer cleanup also failed: {abort_error!r}")
            return False
        if abort_errors:
            if len(abort_errors) == 1:
                raise abort_errors[0]
            raise ExceptionGroup("multiple observers failed to stop", abort_errors)
        raise ObserverError("finish(result) was not called inside the observation context")


def observe(
    game: str,
    root: str | os.PathLike[str],
    trial: Mapping[str, Any],
    observers: Iterable[str],
    **options: Any,
) -> Observation:
    """Create a composable observer scope for one play attempt.

    Usage::

        with observe(game, root, trial, ("video-capture", "input-recording")) as finish:
            finish(run_play_session())

    Keyword options are dependency injection points used by tests and by the
    session runtime: ``bridge``, ``bridge_port``, ``capture_mode``,
    ``scene_id`` and ``request_id_factory``.
    """
    return Observation(game, root, trial, observers, **options)
