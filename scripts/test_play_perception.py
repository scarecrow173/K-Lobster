# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
import asyncio
import json
import tempfile
import unittest
from contextlib import asynccontextmanager
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from play_agent import WorkerModel, screen_scores
from play_session import SessionConfig
import play_studio_agent
from play_perception import DATA, SCREEN, SCREEN_DATA, StudioScreenCapture, model_input, parse_perceptions
from play_studio_agent import RoundDriver, StudioExchange


class PerceptionConfigTest(unittest.TestCase):
    def test_session_to_worker_screen_boundary(self):
        seat = dict(controller="agent", perception="screen", multimodal=True)
        config = dict(runtime="studio", clock="realtime", agent=dict(brain="worker"),
                      seats={"Front": seat, "Rear": dict(controller="agent")})
        parsed = SessionConfig.parse(config)
        self.assertFalse(parsed.seats["Rear"].perception.visual)
        request = dict(role="Front", perception=parsed.seats["Front"].perception.mode,
                       image="frame.png", actions=["Left", "Wait"], view={"secret": 1},
                       question="private", event="turn")
        def reply(prompt, data, schema, limit, temperature):
            self.assertEqual({"role", "image", "actions"}, set(data["current"]))
            return dict(action="Left", intent="左へ")
        scores = screen_scores(WorkerModel(SimpleNamespace(ask=reply)), "", {}, request)
        self.assertEqual({"Left": 1, "Wait": 0}, scores)
        for overrides in (dict(multimodal=False), dict(experience="persistent")):
            with self.assertRaises(ValueError):
                SessionConfig.parse(dict(config, seats={"Front": dict(seat, **overrides)}))
        with self.assertRaises(ValueError):
            SessionConfig.parse(dict(config, agent=dict(brain="local")))

    def test_modes_are_per_seat_and_visual_modes_require_multimodal_capability(self):
        parsed = parse_perceptions({"Front": SCREEN_DATA}, ("Front", "Rear"), multimodal={"Front"})

        self.assertEqual(SCREEN_DATA, parsed["Front"].mode)
        self.assertEqual(DATA, parsed["Rear"].mode)
        self.assertTrue(parsed["Front"].visual)
        self.assertFalse(parsed["Rear"].visual)
        mapped = parse_perceptions({"Front": SCREEN_DATA}, ("Front",), multimodal={"Front": True})
        self.assertTrue(mapped["Front"].multimodal)

        with self.assertRaisesRegex(ValueError, "multimodal"):
            parse_perceptions({"Rear": SCREEN}, ("Front", "Rear"), multimodal={"Front"})
        with self.assertRaisesRegex(ValueError, "multimodal"):
            parse_perceptions({"Front": SCREEN_DATA}, ("Front",), multimodal={"Front": False})
        with self.assertRaisesRegex(ValueError, "non-agent"):
            parse_perceptions({"Spectator": SCREEN_DATA}, ("Front",), multimodal=True)
        with self.assertRaisesRegex(ValueError, "unknown perception mode"):
            parse_perceptions({"Front": "video"}, ("Front",), multimodal=True)

    def test_model_input_separates_screen_only_from_screen_and_data(self):
        request = dict(
            role="Front",
            event="track",
            view={"elapsed": 1.0, "lives": 3},
            actions=["Jump", "Wait"],
            perception=SCREEN,
            image="frames/Front/0001.png",
            frame="frames/Front/0001.png",
        )

        screen = model_input(request)
        self.assertEqual({"role", "actions", "image"}, set(screen))
        self.assertNotIn("view", screen)
        self.assertNotIn("event", screen)

        mixed = model_input(dict(request, perception=SCREEN_DATA))
        self.assertEqual("track", mixed["event"])
        self.assertEqual({"elapsed": 1.0, "lives": 3}, mixed["view"])
        self.assertNotIn("perception", mixed)

        data_request = {k: v for k, v in request.items() if k not in ("perception", "image")}
        self.assertEqual(data_request, model_input(data_request))


class ScreenCaptureTest(unittest.TestCase):
    def test_capture_writes_numbered_frames_and_preserves_relative_artifact_path(self):
        async def run(root):
            calls = []

            async def call(tool, **kwargs):
                calls.append((tool, kwargs))
                return f"png-{len(calls)}".encode()

            capture = StudioScreenCapture(root)
            first = await capture.capture(call, "visual-client", "Front")
            second = await capture.capture(call, "visual-client", "Front")

            self.assertEqual("frames/Front/0001.png", first.frame)
            self.assertEqual("frames/Front/0002.png", second.frame)
            self.assertEqual(b"png-1", (root / first.frame).read_bytes())
            self.assertEqual(b"png-2", (root / second.frame).read_bytes())
            self.assertEqual(["screen_capture", "screen_capture"], [tool for tool, _ in calls])
            self.assertTrue(all(kwargs["capture_id"] for _, kwargs in calls))

        with tempfile.TemporaryDirectory() as temp:
            asyncio.run(run(Path(temp)))

    def test_empty_capture_is_rejected(self):
        async def run(root):
            async def call(tool, **kwargs):
                return b""

            with self.assertRaisesRegex(RuntimeError, "image bytes"):
                await StudioScreenCapture(root).capture(call, "client", "Front")

        with tempfile.TemporaryDirectory() as temp:
            asyncio.run(run(Path(temp)))


class ThreePerceptionDriver(RoundDriver):
    roles = ("Screen", "Mixed", "Data")
    rules = {"Screen": "screen rules", "Mixed": "mixed rules", "Data": "data rules"}
    state_key = "game"
    timeout = 2

    def __init__(self, outer, trial, act):
        super().__init__(outer, trial, act)
        self.submitted = False

    async def start_round(self, observed):
        _, elapsed, received = observed["Screen"]
        self.sync_clock(elapsed, received)

    def step(self, observed):
        state, elapsed, _ = observed["Screen"]
        if state.get("done"):
            return {"clear": True, "mode": "Test", "elapsed": elapsed}
        if not self.submitted:
            self.submitted = True
            for role in self.rules:
                request = dict(role=role, event="track", view={"elapsed": elapsed}, actions=["Launch", "Wait"], budget=0.2)
                self.submit_event(role, request, "Go")

    def input_chain(self, request, action, context):
        return [(0, context)] if action == "Launch" else []


class StudioPerceptionIntegrationTest(unittest.TestCase):
    def adapter(self):
        return SimpleNamespace(Driver=ThreePerceptionDriver, __file__=__file__)

    def test_visual_capability_is_enforced_before_connecting(self):
        clients = ["screen", "mixed", "data"]
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaisesRegex(ValueError, "multimodal"):
                StudioExchange(clients, self.adapter(), {}, perceptions={"Screen": SCREEN}, capture_root=temp)
            with self.assertRaisesRegex(ValueError, "capture root"):
                StudioExchange(clients, self.adapter(), {}, perceptions={"Screen": SCREEN}, multimodal=True)

    def test_only_visual_seats_capture_real_studio_screens_before_inference(self):
        def run(root):
            exchange = StudioExchange(
                ["screen-client", "mixed-client", "data-client"], self.adapter(), {}, poll_interval=0.01,
                perceptions={"Screen": SCREEN, "Mixed": SCREEN_DATA}, multimodal={"Screen", "Mixed"}, capture_root=root)
            transport = SimpleNamespace(captures=[], dispatched=[], order=[])

            async def call(tool, **kwargs):
                if tool == "screen_capture":
                    transport.captures.append(kwargs)
                    transport.order.append(("capture", kwargs["studio_id"]))
                    return b"real-studio-png"
                self.assertEqual("execute_luau", tool)
                code = kwargs["code"]
                if code == play_studio_agent.OBSERVE_CODE:
                    return json.dumps({"states": {"game": {"elapsed": 0, "done": len(transport.dispatched) >= 3}}})
                self.assertEqual(play_studio_agent.dispatch_code("Go"), code)
                transport.dispatched.append(kwargs["studio_id"])
                return True

            @asynccontextmanager
            async def connect():
                yield call

            requests = []

            def act(request):
                if request.get("event") == "clock-sync":
                    return None
                requests.append(request)
                transport.order.append(("act", request["role"]))
                return "Launch"

            with patch.object(play_studio_agent, "connect", connect):
                result = exchange(None, {}, act)
            return exchange, transport, requests, result

        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            exchange, transport, requests, result = run(root)

            self.assertTrue(result["clear"])
            self.assertEqual({"screen-client", "mixed-client"}, {row["studio_id"] for row in transport.captures})
            self.assertEqual(2, len(transport.captures))
            self.assertEqual({"screen-client", "mixed-client", "data-client"}, set(transport.dispatched))
            by_role = {request["role"]: request for request in requests}
            for role, mode in (("Screen", SCREEN), ("Mixed", SCREEN_DATA)):
                request = by_role[role]
                self.assertEqual(mode, request["perception"])
                self.assertEqual(f"frames/{role}/0001.png", request["frame"])
                self.assertEqual(str((root / request["frame"]).resolve()), request["image"])
                self.assertEqual(b"real-studio-png", (root / request["frame"]).read_bytes())
                self.assertIn("view", request)
                client = f"{role.lower()}-client"
                self.assertLess(transport.order.index(("capture", client)), transport.order.index(("act", role)))
            self.assertNotIn("perception", by_role["Data"])
            self.assertNotIn("image", by_role["Data"])

            observations = [event for event in result["events"] if event["kind"] == "perception"]
            self.assertEqual({"Screen", "Mixed"}, {event["role"] for event in observations})
            self.assertEqual(2, len(observations))
            self.assertEqual({"mode": SCREEN, "frame": "frames/Screen/0001.png"},
                             next(event["value"] for event in observations if event["role"] == "Screen"))
            self.assertEqual({"mode": SCREEN_DATA, "frame": "frames/Mixed/0001.png"},
                             next(event["value"] for event in observations if event["role"] == "Mixed"))
            self.assertIn(Path(play_studio_agent.play_perception.__file__).resolve(),
                          {Path(source).resolve() for source in exchange.sources})

    def test_capture_failure_rejects_inference_instead_of_falling_back_to_data(self):
        def run(root):
            exchange = StudioExchange(
                ["screen-client", "mixed-client", "data-client"], self.adapter(), {}, poll_interval=0.01,
                controllers={"Mixed": "human", "Data": "human"},
                perceptions={"Screen": SCREEN}, multimodal={"Screen"}, capture_root=root)
            requests = []

            async def call(tool, **kwargs):
                if tool == "screen_capture":
                    raise RuntimeError("simulated capture failure")
                self.assertEqual("execute_luau", tool)
                self.assertEqual(play_studio_agent.OBSERVE_CODE, kwargs["code"])
                return json.dumps({"states": {"game": {"elapsed": 0, "done": False}}})

            @asynccontextmanager
            async def connect():
                yield call

            def act(request):
                if request.get("event") == "clock-sync":
                    return None
                requests.append(request)
                return "Launch"

            with patch.object(play_studio_agent, "connect", connect):
                with self.assertRaisesRegex(RuntimeError, "simulated capture failure"):
                    exchange(None, {}, act)
            return requests

        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual([], run(Path(temp)))


if __name__ == "__main__":
    unittest.main()
