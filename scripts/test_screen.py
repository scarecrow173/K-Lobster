# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
import asyncio
import io
import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import play_screen
from play_worker import next_question


def state(role="Front", status="Running", elapsed=1.0, player="Player1", solo=False, mode="Hybrid"):
    return dict(
        player=player,
        view=dict(
            role=role,
            status=status,
            elapsed=elapsed,
            solo=solo,
            mode=mode,
            lives=3,
            coins=0,
            score=20,
            nextLane=1,
        ),
    )


class FakeTransport:
    def __init__(self, states, accept=True, fail_press=False, release_results=None):
        self.states = list(states)
        self.accept = accept
        self.fail_press = fail_press
        self.release_results = list(release_results or [])
        self.reads = 0
        self.captures = 0
        self.dispatches = []

    async def __call__(self, tool, **args):
        if tool == "screen_capture":
            self.captures += 1
            return f"png-{self.captures}".encode()
        if tool != "execute_luau":
            raise AssertionError(tool)
        code = args["code"]
        self.assert_client(args)
        if "TandemView" in code:
            index = min(self.reads, len(self.states) - 1)
            self.reads += 1
            return json.dumps(self.states[index])
        if '"dispatch"' in code:
            action = code.split('Invoke("dispatch",')[1].split(",", 1)[0]
            action = json.loads(action)
            value = code.rsplit(",", 1)[1].startswith("true")
            self.dispatches.append((action, value))
            if value and self.fail_press:
                raise RuntimeError("simulated press failure")
            accepted = self.release_results.pop(0) if not value and self.release_results else self.accept
            return json.dumps(dict(accepted=accepted))
        raise AssertionError(code)

    @staticmethod
    def assert_client(args):
        assert args["studio_id"] == "client-1"
        assert args["datamodel_type"] == "Client"


class FakeModel:
    def __init__(self, answers):
        self.answers = list(answers)
        self.calls = []

    def ask(self, system, data, schema, limit, temperature=0):
        self.calls.append((system, data, schema, limit, temperature))
        return self.answers.pop(0)


def args_for(frames, role="Front", player="Player1", hold=0):
    return SimpleNamespace(
        client="client-1",
        role=role,
        run="simulated",
        frames=frames,
        player=player,
        view="TandemView",
        hold=hold,
    )


def output(root):
    root.mkdir(parents=True)
    (root / "frames").mkdir()
    return root


def rows(path):
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


class PlayScreenTest(unittest.TestCase):
    def run_loop(self, transport, model, args, root):
        return asyncio.run(play_screen.run_screen(transport, model, args, output(root)))

    def test_multiple_frames_use_worker_choices_and_save_trace(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [
                state(elapsed=1.0),
                state(elapsed=1.1),
                state(elapsed=1.2),
                state(elapsed=2.0),
            ]
            transport = FakeTransport(states)
            model = FakeModel([
                dict(action="Jump", intent="障害物を避ける"),
                dict(action="Wait", intent="様子を見る"),
            ])
            args = args_for(frames=2, player="Player1")

            result = self.run_loop(transport, model, args, root)

            self.assertEqual(dict(frames=2, stopReason="frame-limit"), result)
            self.assertEqual([("Jump", True), ("Jump", False)], transport.dispatches)
            self.assertEqual(b"png-1", (root / "frames" / "0001.png").read_bytes())
            self.assertEqual(b"png-2", (root / "frames" / "0002.png").read_bytes())
            preflight = json.loads((root / "preflight.json").read_text(encoding="utf-8"))
            self.assertEqual("Player1", preflight["state"]["player"])
            summary = json.loads((root / "summary.json").read_text(encoding="utf-8"))
            self.assertEqual("frame-limit", summary["stopReason"])

            trace = rows(root / "actions.jsonl")
            self.assertEqual(["preflight", "frame", "answer", "dispatch", "frame", "answer", "dispatch"],
                             [row["type"] for row in trace])
            self.assertEqual("wait", trace[-1]["skipped"])
            self.assertEqual(2, len(model.calls))
            for _, data, schema, _, _ in model.calls:
                self.assertEqual({"role", "frame", "image"}, set(data))
                self.assertNotIn("view", data)
                self.assertNotIn("status", data)
                self.assertNotIn("lives", data)
                self.assertNotIn("enum", schema["properties"]["action"])

    def test_restart_action_is_refused_without_dispatch(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [state(), state(elapsed=1.1), state(elapsed=1.2)]
            transport = FakeTransport(states)
            model = FakeModel([dict(action="Restart", intent="やり直す")])

            result = self.run_loop(transport, model, args_for(frames=1), root)

            self.assertEqual("frame-limit", result["stopReason"])
            self.assertEqual([], transport.dispatches)
            refusal = [row for row in rows(root / "actions.jsonl") if row["type"] == "refusal"]
            self.assertEqual("invalid-action-name", refusal[0]["reason"])
            self.assertEqual("Restart", refusal[0]["action"])
    def test_stale_role_recheck_refuses_dispatch(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [state(), state(elapsed=1.1), state(role="Rear", elapsed=1.2)]
            transport = FakeTransport(states)
            model = FakeModel([dict(action="Jump", intent="跳ぶ")])

            result = self.run_loop(transport, model, args_for(frames=1), root)

            self.assertEqual("stale-role", result["stopReason"])
            self.assertEqual([], transport.dispatches)
            refusal = [row for row in rows(root / "actions.jsonl") if row["type"] == "refusal"]
            self.assertEqual("stale-role", refusal[0]["reason"])
            self.assertEqual("Rear", refusal[0]["state"]["role"])

    def test_round_clock_reset_recheck_refuses_dispatch(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [state(elapsed=10), state(elapsed=10.1), state(elapsed=0.2)]
            transport = FakeTransport(states)
            model = FakeModel([dict(action="Jump", intent="跳ぶ")])

            result = self.run_loop(transport, model, args_for(frames=1), root)

            self.assertEqual("frame-limit", result["stopReason"])
            self.assertEqual([], transport.dispatches)
            refusal = [row for row in rows(root / "actions.jsonl") if row["type"] == "refusal"]
            self.assertEqual("round-clock-reset", refusal[0]["reason"])

    def test_terminal_recheck_refuses_dispatch_and_stops(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [state(), state(elapsed=1.1), state(status="Clear", elapsed=1.2)]
            transport = FakeTransport(states)
            model = FakeModel([dict(action="Jump", intent="跳ぶ")])

            result = self.run_loop(transport, model, args_for(frames=3), root)

            self.assertEqual(dict(frames=1, stopReason="terminal"), result)
            self.assertEqual([], transport.dispatches)
            self.assertEqual(1, transport.captures)
            refusal = [row for row in rows(root / "actions.jsonl") if row["type"] == "refusal"]
            self.assertEqual("terminal", refusal[0]["reason"])
            summary = json.loads((root / "summary.json").read_text(encoding="utf-8"))
            self.assertEqual("terminal", summary["stopReason"])

    def test_release_is_attempted_when_press_fails(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [state(), state(elapsed=1.1), state(elapsed=1.2)]
            transport = FakeTransport(states, fail_press=True)
            model = FakeModel([dict(action="Jump", intent="跳ぶ")])

            with self.assertRaisesRegex(RuntimeError, "press failed after release attempt"):
                self.run_loop(transport, model, args_for(frames=1), root)

            self.assertEqual([("Jump", True), ("Jump", False)], transport.dispatches)
            dispatch = [row for row in rows(root / "actions.jsonl") if row["type"] == "dispatch"][0]
            self.assertTrue(dispatch["releaseAttempted"])
            self.assertIn("simulated press failure", dispatch["pressError"])
            summary = json.loads((root / "summary.json").read_text(encoding="utf-8"))
            self.assertEqual("error", summary["stopReason"])

    def test_rejected_release_is_retried_and_reported(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            states = [state(), state(elapsed=1.1), state(elapsed=1.2)]
            transport = FakeTransport(states, release_results=[False, False, False])
            model = FakeModel([dict(action="Jump", intent="跳ぶ")])

            with self.assertRaisesRegex(RuntimeError, "release failed"):
                self.run_loop(transport, model, args_for(frames=1), root)

            self.assertEqual([("Jump", True), ("Jump", False), ("Jump", False), ("Jump", False)],
                             transport.dispatches)
            dispatch = [row for row in rows(root / "actions.jsonl") if row["type"] == "dispatch"][0]
            self.assertEqual(3, dispatch["releaseAttempts"])
            self.assertIn("release rejected", dispatch["releaseError"])

    def test_command_wires_worker_mailbox_model_and_simulated_transport(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp) / "base"
            states = [state(), state(elapsed=1.1), state(elapsed=1.2)]
            transport = FakeTransport(states)
            args = SimpleNamespace(
                client="client-1",
                role="Front",
                run="integration",
                frames=1,
                player="Player1",
                out=str(base),
                view="TandemView",
                hold=0,
            )
            root = base / "integration" / "Front"
            worker_path = root / "worker"
            questions = []

            @asynccontextmanager
            async def fake_connect():
                yield transport

            def worker():
                question = next_question(worker_path, timeout=2)
                questions.append(question)
                return next_question(worker_path, question["id"], dict(action="Jump", intent="跳ぶ"), timeout=2)

            with patch("play_screen.connect", fake_connect), ThreadPoolExecutor(max_workers=1) as pool:
                worker_done = pool.submit(worker)
                with redirect_stdout(io.StringIO()):
                    asyncio.run(play_screen.command(args))
                done = worker_done.result(timeout=2)

            self.assertTrue(done["done"])
            self.assertEqual([("Jump", True), ("Jump", False)], transport.dispatches)
            self.assertTrue((worker_path / "spec.md").is_file())
            self.assertEqual({"role", "frame", "image"}, set(questions[0]["data"]))
            self.assertNotIn("enum", questions[0]["schema"]["properties"]["action"])
            self.assertTrue((root / "frames" / "0001.png").is_file())

    def test_preflight_rejects_wrong_role_or_player_before_capture(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            transport = FakeTransport([state(role="Rear", player="Player2")])
            model = FakeModel([])

            with self.assertRaisesRegex(RuntimeError, "preflight role mismatch"):
                self.run_loop(transport, model, args_for(frames=1), root)
            self.assertEqual(0, transport.captures)

        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "out"
            transport = FakeTransport([state(player="Player2")])
            with self.assertRaisesRegex(RuntimeError, "preflight player mismatch"):
                self.run_loop(transport, model, args_for(frames=1, player="Player1"), root)
            self.assertEqual(0, transport.captures)


if __name__ == "__main__":
    unittest.main()
