# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2", "pillow>=11"]
# ///
"""Run the same two-seat chart through the CLI adapter, the Lune driver and replay."""
import json
import runpy
import tempfile
import unittest
from contextlib import asynccontextmanager
from pathlib import Path
from unittest.mock import AsyncMock, patch

import playtest
from play_session import SessionConfig
from play_studio_agent import load_adapter

FOLDER = Path("games/tandem-rails/playtest")
FIXED = playtest.read(FOLDER / "rhythm-fixed.json")
AGENT = dict(runtime="lune", clock="paused", observers=["input-recording", "metrics"],
             seats={"Front": {"controller": "agent"}, "Rear": {"controller": "agent"}},
             agent={"brain": "local", "decision": "direct"})


def setup(variant, spec, clients=()):
    config = playtest.read(FOLDER / "config.json")
    adapter = load_adapter(FOLDER)
    parser = playtest.create_parser()
    adapter.add_arguments(parser)
    args = parser.parse_args(["session", "tandem-rails", "test", "--variant", variant, "--trial", "10"])
    args.clients = list(clients)
    SessionConfig.parse(spec).configure(args)
    trial = list(playtest.plan(FOLDER, config, variant))[args.trial]
    return args, config, trial, adapter


class RhythmTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def run_fixed(self, variant, label, spec, song=None, *, route=None, seed=None, mix=None):
        args, config, trial, adapter = setup(variant, spec)
        args.rhythm_song = song
        args.rhythm_route, args.rhythm_seed, args.rhythm_mix = route, seed, mix
        out = self.root / label
        with patch.object(playtest, "run_agent") as inference:
            playtest.configured_session(args, FOLDER, config, trial, out, adapter)
            inference.assert_not_called()
        return out / "session" / trial["id"]

    def test_tempo_maps_survive_recording_and_reject_another_song(self):
        verify = runpy.run_path(str(FOLDER / "compare_rhythm.py"))["verify_replay"]
        for mode, song in (("G-1", "g1"), ("G-2", "g2"), ("G-2", "common")):
            with self.subTest(mode=mode, song=song):
                original = self.run_fixed(mode, song, FIXED, song)
                context = {"song": song}
                if mode == "G-2":
                    context["steering"] = "dpad"
                elif song == "g1":
                    context["chart"] = "spool-v1"
                self.assertEqual(playtest.read(original / "inputs.json")["context"], context)
                self.assertEqual(playtest.read(original / "result.json")["song"], song)
                replay = dict(FIXED, seats={r: {"controller": "recorded"} for r in FIXED["seats"]},
                              recording=str(original / "inputs.json"))
                other = self.run_fixed(mode, song + "-replay", replay, song)
                self.assertIn(mode + "/" + song, verify(original, other))
                with self.assertRaisesRegex(ValueError, "context mismatch"):
                    self.run_fixed(mode, "other", replay)
        with self.assertRaisesRegex(ValueError, "match the variant"):
            self.run_fixed("G-1", "wrong", FIXED, "g2")

    def test_old_spool_recordings_keep_the_exercise_on_both_seats(self):
        compare = runpy.run_path(str(FOLDER / "compare_rhythm.py"))
        # Pre-Spool journals carried no chart revision. Play one recorded
        # seat and check that the partner still sees the same old prompts.
        source = self.run_fixed("G-1", "practice", FIXED, "common")
        record = playtest.read(source / "inputs.json")
        record["context"] = {"song": "g1"}
        old = self.root / "before.json"
        old.write_text(json.dumps(record), encoding="utf-8")
        replay = dict(FIXED, seats={"Front": {"controller": "recorded"}, "Rear": {"controller": "cpu"}},
                      recording=str(old))
        previous = self.run_fixed("G-1", "previous", replay, "g1")
        result = playtest.read(previous / "result.json")
        self.assertEqual((result["score"], result["FrontNotes"], result["RearNotes"]), (40400, 178, 178))
        self.assertNotIn("chart", result)
        self.assertEqual(compare["program_context"](result), {"song": "g1"})
        self.assertEqual(playtest.read(previous / "inputs.json")["context"], record["context"])
        record["context"]["chart"] = "unknown"
        old.write_text(json.dumps(record), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "context mismatch"):
            self.run_fixed("G-1", "invalid-revision", replay, "g1")

    def test_detour_replay_checks_resolved_route_layout_and_every_mix_boundary(self):
        verify = runpy.run_path(str(FOLDER / "compare_rhythm.py"))["verify_replay"]
        for mode, seed, scene, song in (("G-1", 3, "cupboard", "common"), ("G-2", 1, "boss", "g2")):
            with self.subTest(mode=mode):
                first = self.run_fixed(mode, scene, FIXED, song, route="shuffle", seed=seed, mix="full")
                journal = playtest.read(first / "inputs.json")
                self.assertEqual(journal["context"]["route"], scene)
                self.assertEqual(journal["context"]["seed"], seed)
                self.assertEqual(journal["context"]["mix"], "full")
                replay = dict(FIXED, seats={r: {"controller": "recorded"} for r in FIXED["seats"]},
                              recording=str(first / "inputs.json"))
                second = self.run_fixed(mode, scene + "-copy", replay, song)
                self.assertIn(scene, verify(first, second))
                for option in (dict(route="continue"), dict(seed=11), dict(mix="adaptive")):
                    with self.assertRaisesRegex(ValueError, "context mismatch"):
                        self.run_fixed(mode, "invalid", replay, song, **option)
                path = second / "result.json"
                result = playtest.read(path)
                self.assertEqual([e["layers"] for e in result["arrangement"]], [3] * 22)
                self.assertEqual(result["courseLayout"]["seed"], seed)
                # Studio adds a seat layout to the same result that is compared to Lune.
                playtest.save(path, dict(result, layout="SideBySide"))
                self.assertIn(scene, verify(first, second))
                for field, index, key, change in (("arrangement", 8, "layers", 2), ("legs", 2, "offset", 0)):
                    copy = playtest.read(first / "result.json")
                    copy[field][index][key] = change
                    playtest.save(path, copy)
                    with self.assertRaisesRegex(ValueError, "timeline mismatch"):
                        verify(first, second)

    def test_detour_has_eleven_agent_passages_and_public_now_playing_only(self):
        for mode in ("G-1", "G-2"):
            args, _, trial, adapter = setup(mode, AGENT)
            args.rhythm_song, args.rhythm_route = "common", "cupboard"
            trial["controllers"] = args.session_config.controllers
            driver = adapter.session_transport(args, trial)
            driver.validate(trial)
            views = []

            def decide(message):
                if message["role"] == "Front":
                    views.append(message["view"])
                return "Steady"

            result = driver(None, trial, decide)
            self.assertAlmostEqual(result["elapsed"], 145.92)
            self.assertEqual([v["playing"] for v in views], ["common"]*4 + ["cupboard"]*4 + ["common"]*3)
            for i, view in enumerate(views):
                self.assertAlmostEqual(view["beat"], i * 32, delta=0.03)
                self.assertIn(view["layers"], (1, 2, 3))
                self.assertFalse({"seed", "layout", "courseLayout", "legs", "arrangement", "route"} & view.keys())

    def test_rhythm_route_options_rejected_before_play(self):
        for options in (dict(route="boss"), dict(mix="full"), dict(seed=3)):
            with self.assertRaisesRegex(ValueError, "require --rhythm-song"):
                self.run_fixed("G-2", "invalid", FIXED, **options)
        for seed in (0, -1, 2147483647, True, 1.5):
            with self.assertRaisesRegex(ValueError, "rhythm-seed"):
                self.run_fixed("G-1", "invalid", FIXED, "common", seed=seed)

    def test_legacy_steering_is_scoped_to_replayed_front(self):
        source = self.run_fixed("G-2", "source", FIXED, "g2")
        path = source / "inputs.json"
        journal = playtest.read(path)
        journal["context"].pop("steering")
        playtest.save(path, journal)
        replay = dict(FIXED, seats={r: {"controller": "recorded"} for r in FIXED["seats"]},
                      recording=str(path))
        old = self.run_fixed("G-2", "old", replay, "g2")
        self.assertNotIn("steering", playtest.read(old / "result.json"))
        self.assertGreater(playtest.read(old / "result.json")["FrontMiss"], 0)
        replay["seats"]["Front"] = {"controller": "fixed-policy"}
        mixed = self.run_fixed("G-2", "mixed", replay, "g2")
        self.assertEqual(playtest.read(mixed / "inputs.json")["context"], {"song": "g2", "steering": "dpad"})
        self.assertEqual(playtest.read(mixed / "result.json")["FrontMiss"], 0)
        journal["context"]["steering"] = "other"
        playtest.save(path, journal)
        with self.assertRaisesRegex(ValueError, "context mismatch"):
            self.run_fixed("G-2", "unknown", replay, "g2")

    def test_focus_follows_eight_bars_instead_of_a_fixed_number_of_seconds(self):
        args, _, trial, adapter = setup("G-2", AGENT)
        args.rhythm_song = "g2"
        trial["controllers"] = args.session_config.controllers
        transport = adapter.session_transport(args, trial)
        transport.validate(trial)
        frames = []
        def act(message):
            if message["role"] == "Front":
                frames.append(message["view"])
            return "Steady"
        transport(None, trial, act)
        self.assertEqual([f["bpm"] for f in frames], [150, 125, 187.5, 150, 150, 150, 150])
        for i, (frame, time) in enumerate(zip(frames, (0, 12.8, 28.16, 38.4, 51.2, 64, 76.8))):
            self.assertAlmostEqual(frame["elapsed"], time, delta=0.009)
            self.assertAlmostEqual(frame["beat"], i * 32, delta=0.03)
            self.assertNotIn("chart", frame)

    def test_round_trip_and_optional_observers(self):
        verify = runpy.run_path(str(FOLDER / "compare_rhythm.py"))["verify_replay"]
        for mode in ("G-1", "G-2"):
            with self.subTest(mode=mode):
                a = self.run_fixed(mode, mode, FIXED)
                plain = self.run_fixed(mode, mode + "-plain", dict(FIXED, observers=[]))
                self.assertEqual(playtest.read(a / "result.json"), playtest.read(plain / "result.json"))
                self.assertEqual({p.name for p in plain.iterdir()}, {"result.json", "session.json"})
                metrics = playtest.read(a / "metrics.json")
                self.assertEqual(metrics["scoreRate"], 1)
                self.assertGreater(metrics["syncPairs"], 0)
                self.assertEqual("FrontHoldRate" in metrics, mode == "G-2")
                inputs = playtest.read(a / "inputs.json")["inputs"]
                self.assertGreater(len(inputs), 600)
                self.assertEqual({row["seat"] for row in inputs}, {"Front", "Rear"})
                replay = dict(FIXED, seats={r: {"controller": "recorded"} for r in FIXED["seats"]},
                              recording=str(a / "inputs.json"))
                b = self.run_fixed(mode, mode + "-replay", replay)
                self.assertEqual(inputs, playtest.read(b / "inputs.json")["inputs"])
                self.assertEqual(metrics, playtest.read(b / "metrics.json"))
                self.assertIn(mode, verify(a.parents[1], b.parents[1]))
                mixed = dict(replay, seats={"Front": {"controller": "recorded"}, "Rear": {"controller": "cpu"}})
                c = self.run_fixed(mode, mode + "-mixed", mixed)
                self.assertEqual(metrics, playtest.read(c / "metrics.json"))
                with self.assertRaisesRegex(ValueError, "both replay seats"):
                    verify(a, c)

    def test_replay_verification_compares_every_edge_and_game_metric(self):
        verify = runpy.run_path(str(FOLDER / "compare_rhythm.py"))["verify_replay"]
        a = self.run_fixed("G-2", "original", FIXED)
        spec = dict(FIXED, seats={r: {"controller": "recorded"} for r in FIXED["seats"]},
                    recording=str(a / "inputs.json"), observers=["input-recording"])
        b = self.run_fixed("G-2", "replay", spec)
        with self.assertRaisesRegex(ValueError, "distinct"):
            verify(b, b)
        path = b / "inputs.json"
        journal = playtest.read(path)
        original = journal["inputs"][0]
        for change in ({"at": original["at"] + .000001}, {"action": "RUp"}):
            journal["inputs"][0] = dict(original, **change)
            playtest.save(path, journal)
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, "input 1:"):
                verify(a, b)
        journal["inputs"][0] = original
        journal["inputs"][0:2] = reversed(journal["inputs"][0:2])
        playtest.save(path, journal)
        with self.assertRaisesRegex(ValueError, "input 1:"):
            verify(a, b)
        playtest.save(path, playtest.read(a / "inputs.json"))
        result = playtest.read(b / "result.json")
        playtest.save(b / "result.json", dict(result, audioDeferred=3, audioScheduled=101,
                                              audioMaxDeferralMs=200, dropped=0))
        self.assertIn("G-2", verify(a, b))
        playtest.save(b / "result.json", dict(result, RearBiasMs=result["RearBiasMs"] + .01))
        with self.assertRaisesRegex(ValueError, "metric RearBiasMs"):
            verify(a, b)
        playtest.save(b / "result.json", result)
        playtest.save(a / "metrics.json", dict(playtest.read(a / "metrics.json"), score=1))
        with self.assertRaisesRegex(ValueError, "metrics.json"):
            verify(a, b)

    def test_shared_screen_samples_use_only_the_declared_roles(self):
        for name, expected in [("rhythm-pads", {"Front": "human", "Rear": "human"}),
                               ("rhythm-studio", {"Front": "human", "Rear": "agent"})]:
            args, _, trial, adapter = setup("G-1", playtest.read(FOLDER / f"{name}.json"), ["one"])
            trial["controllers"] = args.session_config.controllers
            self.assertEqual(trial["controllers"], expected)
            self.assertEqual(args.clock, "realtime")
            self.assertIn("input-recording", args.session_config.observers)
            driver = adapter.session_transport(args, trial)
            driver.validate(trial)
            self.assertEqual(set(driver.payload(trial)["players"]), {r for r, c in expected.items() if c == "agent"})

    def test_full_silence_remains_a_valid_empty_journal(self):
        path = self.root / "silent.json"
        empty = dict(variant="G-2", opponent=None, inputs=[])
        playtest.save(path, empty)
        spec = dict(FIXED, recording=str(path), seats={r: {"controller":"recorded"} for r in FIXED["seats"]})
        folder = self.run_fixed("G-2", "silent", spec)
        self.assertEqual(playtest.read(folder / "inputs.json"), empty)
        metrics = playtest.read(folder / "metrics.json")
        self.assertEqual(metrics["score"], 0)
        self.assertEqual(metrics["syncMissing"], metrics["syncGroups"])
        self.assertNotIn("syncMeanAbsMs", metrics)
        for role in FIXED["seats"]:
            self.assertEqual(metrics[role+"Miss"], metrics[role+"Notes"])
            self.assertEqual(metrics[role+"LongestGapMs"], round(metrics["elapsed"] * 1000))

    def test_bad_recordings_rejected_before_play(self):
        path = self.root / "invalid.json"
        spec = dict(FIXED, recording=str(path), seats={"Front": {"controller": "recorded"}, "Rear": {"controller": "cpu"}})
        for action in ("Jump", "AUp"):
            path.write_text(json.dumps(dict(variant="G-2", inputs=[dict(seat="Front", at=0, action=action)])))
            with self.assertRaisesRegex(ValueError, "rhythm input"):
                self.run_fixed("G-2", "invalid", spec)
            self.assertFalse((self.root / "invalid").exists())
        with self.assertRaisesRegex(ValueError, "mismatch"):
            self.run_fixed("G-1", "wrong-mode", spec)

    def test_policy_sees_only_public_facts_and_affects_both_lanes(self):
        args, config, trial, adapter = setup("G-2", AGENT)
        requests = []
        def action(request):
            requests.append(request)
            return "Wait" if request["role"] == "Front" else "Steady"

        def run(args, folder, trial, out, exchange):
            return exchange(None, trial, action)

        with patch.object(playtest, "run_agent", side_effect=run):
            result = playtest.configured_session(args, FOLDER, config, trial, self.root, adapter)
        self.assertEqual([r["role"] for r in requests], ["Front", "Rear"] * 7)
        self.assertEqual([r["view"]["elapsed"] for r in requests[::2]], [round(i * 12.8, 3) for i in range(7)])
        for request in requests:
            self.assertEqual(set(request["view"]), {"mode", "elapsed", "score", "links", "energy", "symbols", "partnerGold"})
            self.assertEqual(request["actions"], ["Steady", "Link", "Wait"])
            for glyph in request["view"]["symbols"]:
                self.assertEqual(set(glyph), {"gold", "key", "x"})
                self.assertGreater(glyph["x"], 0)
                self.assertLessEqual(glyph["x"], 1)
        self.assertGreater(result["FrontMiss"], result["FrontNotes"] * .95)
        self.assertGreater(result["RearAccuracy"], .95)
        counts = {e["role"]: e["value"] for e in result["events"] if e["kind"] == "inputCount"}
        for role in ("Front", "Rear"):
            self.assertEqual(counts[role], sum(row["seat"] == role for row in result["acceptedInputs"]))
        self.assertNotIn("cue", trial["players"]["Front"])

    def test_compare_requires_matched_trials_and_valid_decision_logs(self):
        report = runpy.run_path(str(FOLDER / "compare_rhythm.py"))
        compare = report["comparison"]
        def assemble(mode):
            args, _, trial, adapter = setup(mode, AGENT)
            trial["controllers"] = args.session_config.controllers
            driver = adapter.session_transport(args, trial)
            driver.validate(trial)
            folder = self.root / mode
            folder.mkdir()
            def decide(request):
                with (folder / (request["role"] + ".jsonl")).open("a") as stream:
                    print(json.dumps(dict(request, action="Steady", missedDeadline=False)), file=stream)
                return "Steady"
            result = driver(None, trial, decide)
            result.update(dropped=0)
            identity = dict(trial=trial, clock="realtime", driver="rhythm-studio", protocol="same")
            session = dict(runtime="studio", seats=AGENT["seats"])
            playtest.save(folder / "session.json", session)
            playtest.save(folder / "identity.json", dict(identity=identity, game={"chart":"same"}))
            playtest.save(folder / "result.json", result)
            return folder
        one, two = assemble("G-1"), assemble("G-2")
        text = report["render"](compare(two, one))
        self.assertIn("G-1 | G-2", text)
        self.assertIn("長押し完遂率 | — |", text)
        self.assertIn("最長無入力時間", text)
        self.assertIn("同期失敗", text)
        with self.assertRaisesRegex(ValueError, "identical"):
            compare(one, one)
        for file, key, new, message in (
                ("identity.json", "game", {"chart":"different"}, "identical"),
                ("result.json", "dropped", 1, "rejected cues"),
                ("result.json", "scoreRate", 0, "score")):
            path = two / file
            old = playtest.read(path)
            playtest.save(path, dict(old, **{key:new}))
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, message):
                compare(one, two)
            playtest.save(path, old)
        path = two / "Front.jsonl"
        turns = path.read_text().splitlines()
        turns[-1] = json.dumps(dict(json.loads(turns[-1]), missedDeadline=True))
        path.write_text("\n".join(turns))
        with self.assertRaisesRegex(ValueError, "deadline"):
            compare(one, two)
        path.write_text("\n".join(turns[:-1]))
        with self.assertRaisesRegex(ValueError, "incomplete"):
            compare(one, two)

    def test_rhythm_presentation_is_a_studio_setting_independent_of_the_seats(self):
        for mode, view, expected in [
                ("G-1", None, "3d"), ("G-1", "3d", "3d"), ("G-1", "2d", "2d"),
                ("G-2", None, "3d"), ("G-2", "3d", "3d"), ("G-2", "2d", "2d")]:
            args, _, trial, adapter = setup(mode, playtest.read(FOLDER / "rhythm-studio.json"), ["one"])
            trial["controllers"] = args.session_config.controllers
            args.rhythm_view = view
            driver = adapter.session_transport(args, trial)
            driver.validate(trial)
            self.assertEqual(driver.payload(trial)["presentation"], expected)
            self.assertIn("../src/client/RhythmRide/init.luau", driver.game_sources)
            self.assertIn("../src/client/RhythmRide/Layout.luau", driver.game_sources)
            self.assertIn("../src/shared/RhythmRailFrame.luau", driver.game_sources)
            self.assertTrue(all((FOLDER / source).is_file() for source in driver.game_sources))
        args, _, trial, adapter = setup("G-1", playtest.read(FOLDER / "rhythm-pads.json"), ["one"])
        trial["controllers"] = args.session_config.controllers
        args.rhythm_view = "3d"
        driver = adapter.session_transport(args, trial)
        driver.validate(trial)
        payload = driver.payload(trial)
        self.assertEqual(payload["presentation"], "3d")
        self.assertEqual(payload["controllers"], {"Front": "human", "Rear": "human"})
        args, _, trial, adapter = setup("G-2", FIXED)
        args.rhythm_view = "3d"
        with self.assertRaisesRegex(ValueError, "requires Studio"):
            adapter.session_transport(args, trial)

    def test_studio_uses_one_client_and_routes_only_agent_focus_over_the_bridge(self):
        spec = dict(runtime="studio", clock="realtime", seats={"Front": {"controller": "agent"},
                    "Rear": {"controller": "human"}}, agent={"brain": "local", "decision": "hierarchical"})
        args, _, trial, adapter = setup("G-2", spec, ["shared"])
        trial["controllers"] = args.session_config.controllers
        transport = adapter.session_transport(args, trial)
        transport.validate(trial)
        roles, sections, received = [], [], []
        journal = [dict(action="ADown" if i % 2 == 0 else "AUp", at=i, seat="Rear") for i in range(70)]

        @asynccontextmanager
        async def connect():
            async def call(tool, studio_id, datamodel_type, code):
                self.assertEqual((tool, studio_id, datamodel_type), ("execute_luau", "shared", "Client"))
                if "observeJSON" in code:
                    frame = dict(mode="G-2", score=0, energy=0, elapsed=len(sections) * 12.8,
                                 links=0, lanes={"Front": {}, "Rear": []})
                    return json.dumps({"states": {"rhythm": frame}})
                if 'Invoke("dispatch","RhythmFocus"' in code:
                    self.assertIn("Front", code)
                    self.assertIn("Link", code)
                    sections.append(code)
                    return "true"
                if 'Invoke("start"' in code:
                    return "true"
                if 'Invoke("result"' in code:
                    if len(sections) < 7:
                        return '{"status":"Running"}'
                    return json.dumps({"count":len(journal), "result":{"mode":"G-2","elapsed":89.6,"presentation":"3d"}})
                if 'Invoke("inputs"' in code:
                    page = journal[len(received):len(received)+64]
                    received.extend(page)
                    return json.dumps(page)
                self.fail("unexpected Studio operation")
            yield call

        def act(msg):
            if msg["event"] == "rhythmFocus":
                roles.append(msg["role"])
                return "Link"
            self.assertEqual(msg["event"], "clock-sync")
        with patch.dict(transport.play_studio.__globals__, {"connect":connect}), patch("asyncio.sleep", new=AsyncMock()):
            result = transport(None, trial, act)
        self.assertEqual(roles, ["Front"]*7)
        self.assertEqual(result["acceptedInputs"], journal)

    def test_pad_wait_precedes_the_song_and_does_not_poll_for_decisions(self):
        args, _, trial, adapter = setup("G-2", playtest.read(FOLDER / "rhythm-studio.json"), ["one"])
        args.wait_for_pad = True
        driver = adapter.session_transport(args, trial)
        states = iter(["WaitingForPad", "WaitingForPad", "Stopped"])
        commands = []

        @asynccontextmanager
        async def connect():
            async def call(tool, studio_id, datamodel_type, code):
                for command in ("arm", "result", "cancel"):
                    if f'Invoke("{command}"' in code:
                        commands.append(command)
                        if command == "result":
                            status = next(states)
                            return json.dumps(dict(status=status, error="cancelled" if status == "Stopped" else None))
                        return "true"
                self.fail("unexpected observation or decision while waiting")
            yield call

        with patch.dict(driver.play_studio.__globals__, {"connect":connect}), patch("asyncio.sleep", new=AsyncMock()):
            with self.assertRaisesRegex(RuntimeError, "cancelled"):
                trial["controllers"] = args.session_config.controllers
                driver(None, trial, self.fail)
        self.assertEqual(commands, ["arm", "result", "result", "result", "cancel"])

        for spec, clients in [(FIXED, []), (dict(FIXED, runtime="studio", clock="realtime"), ["shared"])]:
            args, _, trial, adapter = setup("G-1", spec, clients)
            args.wait_for_pad = True
            with self.assertRaisesRegex(ValueError, "human seat"):
                adapter.session_transport(args, trial)

    def test_shared_studio_rejects_wrong_window_count_or_controller_hosts(self):
        settings = dict(FIXED, runtime="studio", clock="realtime",
                        seats={"Front":{"controller":"fixed-policy"}, "Rear":{"controller":"cpu","host":"studio-client"}})
        for clients in ([], ["one", "two"]):
            args, _, trial, adapter = setup("G-1", settings, clients)
            with self.assertRaisesRegex(ValueError, "one shared"):
                adapter.session_transport(args, trial)
        wrong = dict(settings, seats={"Front":{"controller":"cpu"}, "Rear":{"controller":"human"}})
        args, _, trial, adapter = setup("G-1", wrong, ["one"])
        with self.assertRaisesRegex(ValueError, "studio-client"):
            adapter.session_transport(args, trial)

    def test_reject_extra_seats_and_unsupported_observations(self):
        extra = dict(FIXED, seats=dict(FIXED["seats"], Cat={"controller": "cpu"}))
        with self.assertRaisesRegex(ValueError, "seats"):
            self.run_fixed("G-2", "bad-seats", extra)
        visual = dict(AGENT, agent={"observation": "visual", "decision": "direct", "brain": "worker"})
        with self.assertRaisesRegex(ValueError, "data observation"):
            self.run_fixed("G-2", "visual", visual)


if __name__ == "__main__":
    unittest.main()
