# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Offline tests for play_observers.py; no OBS, bridge process, or recording is used."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import play_observers
from play_observers import observe


class FakeBridge:
    def __init__(self, *, start_error: Exception | None = None, stop_error: Exception | None = None):
        self.start_error = start_error
        self.stop_error = stop_error
        self.start_payloads = []
        self.stop_ids = []

    def start(self, payload):
        self.start_payloads.append(dict(payload))
        if self.start_error is not None:
            raise self.start_error
        return {"ok": True, "requestId": payload["requestId"], "recording": True, "dryRun": True}

    def stop(self, request_id):
        self.stop_ids.append(request_id)
        if self.stop_error is not None:
            raise self.stop_error
        return {
            "ok": True,
            "requestId": request_id,
            "outputPath": "captures/tandem-rails/play_session_20260101_000000/original.mp4",
            "sizeBytes": 1234,
            "duration": 2.5,
            "obsDuration": 2.6,
            "dryRun": True,
        }


class FakeResponse:
    def __init__(self, payload):
        self.payload = payload

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        return None

    def read(self):
        return json.dumps(self.payload).encode("utf-8")


class FakeOpener:
    def __init__(self):
        self.calls = []

    def open(self, request, timeout):
        self.calls.append((request, timeout))
        payload = {"ok": True, "requestId": "owner-http", "recording": True}
        if request.full_url.endswith("/record/stop"):
            payload = {"ok": True, "requestId": "owner-http", "outputPath": "captures/game/video.mp4"}
        return FakeResponse(payload)


def trial():
    return {"id": "front-rear-0", "variant": "Hybrid", "opponent": "HybridCat"}


def result(events):
    return {"clear": True, "events": events}


class PlayObserversTest(unittest.TestCase):
    def test_input_recording_writes_accepted_primitives_only(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "trial"
            events = [
                {"at": 1.0, "role": "Front", "kind": "input", "value": "Jump"},
                {"at": 1.0, "role": "Front", "kind": "transportRejected", "value": "Jump"},
                {"at": 1.0, "role": "Front", "kind": "input", "value": "Jump"},
                {"at": 2.0, "role": "Rear", "kind": "input", "value": "Left"},
                {"at": 0.5, "role": "Front", "kind": "decisionInput", "value": "JumpLate"},
                {"at": 3.0, "role": "Cat", "kind": "input", "value": "CatTrap"},
                {"at": 4.0, "role": "Rear", "kind": "damage", "value": 1},
                {"at": 5.0, "role": "Rear", "kind": "transportRejected", "value": "Right"},
            ]
            with observe("tandem-rails", root, trial(), ("input-recording",)) as finish:
                artifacts = finish(result(events))

            data = json.loads((root / "inputs.json").read_text(encoding="utf-8"))
            self.assertEqual({"variant", "opponent", "inputs"}, set(data))
            self.assertEqual("Hybrid", data["variant"])
            self.assertEqual("HybridCat", data["opponent"])
            self.assertEqual(
                [
                    {"at": 1.0, "seat": "Front", "action": "Jump"},
                    {"at": 2.0, "seat": "Rear", "action": "Left"},
                    {"at": 3.0, "seat": "Cat", "action": "CatTrap"},
                ],
                data["inputs"],
            )
            self.assertEqual({"path": "inputs.json", "inputs": 3}, artifacts["input-recording"])

    def test_input_recording_preserves_same_time_stream_order_for_replay(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            events = [
                {"at": 1.0, "role": "Rear", "kind": "input", "value": "Right"},
                {"at": 1.0, "role": "Front", "kind": "input", "value": "PingLeft"},
            ]
            with observe("tandem-rails", root, trial(), ("input-recording",)) as finish:
                finish(result(events))
            rows = json.loads((root / "inputs.json").read_text(encoding="utf-8"))["inputs"]
            self.assertEqual(["Right", "PingLeft"], [row["action"] for row in rows])

    def test_input_recording_rejects_out_of_order_primitives(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            events = [
                {"at": 2.0, "role": "Rear", "kind": "input", "value": "Right"},
                {"at": 1.0, "role": "Front", "kind": "input", "value": "PingLeft"},
            ]
            with observe("tandem-rails", root, trial(), ("input-recording",)) as finish:
                with self.assertRaisesRegex(ValueError, "nondecreasing"):
                    finish(result(events))
            self.assertFalse((root / "inputs.json").exists())

    def test_malformed_input_events_are_rejected_without_an_artifact(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            invalid = result([{"at": float("nan"), "role": "Front", "kind": "input", "value": "Jump"}])
            with observe("tandem-rails", root, trial(), ("input-recording",)) as finish:
                with self.assertRaisesRegex(ValueError, "finite numeric at"):
                    finish(invalid)
            self.assertFalse((root / "inputs.json").exists())

    def test_reserved_observer_names_compose_without_false_artifacts(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with observe("tandem-rails", root, trial(), ("spectator", "assessment", "metrics")) as finish:
                artifacts = finish({"events": []})
            self.assertEqual({}, artifacts)
            self.assertEqual([], list(root.iterdir()))

    def test_input_recording_requires_trial_variant_before_side_effects(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "new"
            incomplete = {"id": "trial", "opponent": "HybridCat"}
            with self.assertRaisesRegex(ValueError, "trial.variant"):
                observe("tandem-rails", root, incomplete, ("input-recording",))
            self.assertFalse(root.exists())

    def test_observer_names_are_validated_before_side_effects(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "new"
            bridge = FakeBridge()
            for names in (("unknown",), ("input-recording", "input-recording")):
                with self.assertRaises(ValueError):
                    observe("tandem-rails", root, trial(), names, bridge=bridge)
            with self.assertRaises(ValueError):
                observe("tandem-rails", root, trial(), "input-recording", bridge=bridge)
            self.assertFalse(root.exists())
            self.assertEqual([], bridge.start_payloads)

    def test_loopback_bridge_client_posts_json_without_a_proxy(self):
        opener = FakeOpener()
        with patch.object(play_observers.urllib.request, "build_opener", return_value=opener) as build_opener:
            client = play_observers.ObsBridgeClient(port=18766, timeout=3.0)
        self.assertEqual(1, len(build_opener.call_args[0]))
        started = client.start({"game": "tandem-rails", "sceneId": "play_session", "requestId": "owner-http"})
        stopped = client.stop("owner-http")
        self.assertTrue(started["recording"])
        self.assertEqual("captures/game/video.mp4", stopped["outputPath"])
        self.assertEqual(2, len(opener.calls))
        for request, timeout in opener.calls:
            self.assertEqual(3.0, timeout)
            self.assertTrue(request.full_url.startswith("http://127.0.0.1:18766/record/"))
            self.assertEqual("application/json", request.get_header("Content-type"))
        self.assertEqual("owner-http", json.loads(opener.calls[0][0].data.decode("utf-8"))["requestId"])
        self.assertEqual({"requestId": "owner-http"}, json.loads(opener.calls[1][0].data.decode("utf-8")))

    def test_video_capture_uses_game_preflight_payload_owner_and_separate_metadata(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bridge = FakeBridge()
            events = [{"at": 1.25, "role": "Front", "kind": "input", "value": "Jump"}]
            with observe(
                "tandem-rails",
                root,
                trial(),
                ("video-capture", "input-recording"),
                bridge=bridge,
                request_id_factory=lambda: "owner-1",
            ) as finish:
                self.assertEqual(1, len(bridge.start_payloads))
                artifacts = finish(result(events))

            self.assertEqual(["owner-1"], bridge.stop_ids)
            payload = bridge.start_payloads[0]
            self.assertEqual(
                {"game": "tandem-rails", "sceneId": "play_session", "mode": "debug", "requestId": "owner-1"},
                payload,
            )

            video = json.loads((root / "video.json").read_text(encoding="utf-8"))
            self.assertEqual("video-capture", video["observer"])
            self.assertEqual("tandem-rails", video["game"])
            self.assertEqual("play_session", video["sceneId"])
            self.assertEqual("debug", video["mode"])
            self.assertEqual("Hybrid", video["variant"])
            self.assertEqual("HybridCat", video["opponent"])
            self.assertEqual("front-rear-0", video["trialId"])
            self.assertEqual("owner-1", video["requestId"])
            self.assertEqual("captures/tandem-rails/play_session_20260101_000000/original.mp4", video["outputPath"])
            self.assertEqual(2.5, video["duration"])

            inputs = json.loads((root / "inputs.json").read_text(encoding="utf-8"))
            self.assertNotIn("outputPath", inputs)
            self.assertEqual("video.json", artifacts["video-capture"]["path"])

    def test_existing_artifact_is_rejected_before_video_starts(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "inputs.json").write_text("{}", encoding="utf-8")
            bridge = FakeBridge()
            with self.assertRaises(FileExistsError):
                with observe(
                    "tandem-rails",
                    root,
                    trial(),
                    ("video-capture", "input-recording"),
                    bridge=bridge,
                ):
                    pass
            self.assertEqual([], bridge.start_payloads)

    def test_play_exception_stops_only_a_successfully_started_recording(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bridge = FakeBridge()
            with self.assertRaisesRegex(RuntimeError, "play failed"):
                with observe(
                    "tandem-rails",
                    root,
                    trial(),
                    ("video-capture",),
                    bridge=bridge,
                    request_id_factory=lambda: "owner-2",
                ):
                    raise RuntimeError("play failed")
            self.assertEqual(["owner-2"], bridge.stop_ids)
            self.assertFalse((root / "video.json").exists())

    def test_start_failure_is_not_treated_as_owned_recording(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bridge = FakeBridge(start_error=play_observers.BridgeError("start failed"))
            with self.assertRaises(play_observers.BridgeError):
                with observe("tandem-rails", root, trial(), ("video-capture",), bridge=bridge):
                    pass
            self.assertEqual([], bridge.stop_ids)
            self.assertFalse((root / "video.json").exists())

    def test_finish_is_required_and_one_shot(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with self.assertRaisesRegex(play_observers.ObserverError, "finish"):
                with observe("tandem-rails", root, trial(), ("input-recording",)):
                    pass

            second = Path(temp) / "second"
            with observe("tandem-rails", second, trial(), ("input-recording",)) as finish:
                finish(result([]))
                with self.assertRaisesRegex(play_observers.ObserverError, "only once"):
                    finish(result([]))

    def test_input_failure_does_not_prevent_video_stop(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bridge = FakeBridge()
            invalid = result([{"at": 1.0, "role": "", "kind": "input", "value": "Jump"}])
            with observe(
                "tandem-rails",
                root,
                trial(),
                ("video-capture", "input-recording"),
                bridge=bridge,
                request_id_factory=lambda: "owner-3",
            ) as finish:
                with self.assertRaisesRegex(ValueError, "non-empty role"):
                    finish(invalid)
            self.assertEqual(["owner-3"], bridge.stop_ids)
            self.assertTrue((root / "video.json").is_file())
            self.assertFalse((root / "inputs.json").exists())


if __name__ == "__main__":
    unittest.main()
