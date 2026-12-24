# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2", "pillow>=11"]
# ///
import asyncio
import io
import json
import math
import runpy
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager, redirect_stdout
from pathlib import Path
from threading import Event
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from PIL import Image

import play_bench
import play_contract
import play_studio_agent
import playtest
from play_agent import TEXT, compare, load_visual, obj, validate, visual_input
from play_choice import ChoiceRuntime, distribution
from play_feedback import basic_note
from play_pipe import exchange
from play_session import SessionConfig
from play_worker import Mailbox, next_question, publish
from playtest import PRESETS, live, live_report, plan, replay, resolve_preset, summary


class PlaytestTest(unittest.TestCase):
    def test_input_recording_preserves_the_adapters_content_selection(self):
        from play_observers import InputRecordingObserver
        trial = dict(variant="practice", recordingContext={"level": "hill"})
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            InputRecordingObserver(root, trial).finish({"acceptedInputs": []})
            path = root / "inputs.json"
            self.assertEqual(playtest.read_inputs(path, trial, ()), [])
            for other in (dict(variant="practice"), dict(trial, recordingContext={"level": "lake"})):
                with self.assertRaisesRegex(ValueError, "context mismatch"):
                    playtest.read_inputs(path, other, ())

    def test_session_presets_keep_controller_clock_and_observer_semantics(self):
        for preset, (brain, decision, clock, observation) in PRESETS.items():
            with self.subTest(preset=preset):
                args = playtest.create_parser().parse_args(["agent", "example", "run", "--preset", preset])
                resolve_preset(args)
                if observation != "data":
                    with self.assertRaisesRegex(ValueError, "data"):
                        playtest.preset_session(args, ["one", "two"])
                    continue
                session = playtest.preset_session(args, ["one", "two"])
                self.assertEqual(session.clock, clock)
                self.assertEqual(session.runtime, "lune")
                self.assertIn("metrics", session.observers)
                self.assertIn("input-recording", session.observers)
                self.assertEqual(set(session.seats), {"one", "two"})
                if brain == "fixed":
                    self.assertEqual(set(session.controllers.values()), {"fixed-policy"})
                    self.assertNotIn("assessment", session.observers)
                else:
                    self.assertEqual(set(session.controllers.values()), {"agent"})
                    self.assertEqual(session.brain, brain)
                    self.assertIn("assessment", session.observers)
                    self.assertEqual(session.decision, "hierarchical" if decision == "choice" else decision)

    def test_session_variant_requires_an_explicit_driver(self):
        session = SessionConfig.parse({"runtime": "lune", "clock": "fixed", "seats": {"one": {"controller": "cpu"}}})
        for adapter in (None, SimpleNamespace(session_transport=lambda *_: None)):
            with self.subTest(adapter=adapter), self.assertRaisesRegex(ValueError, "session_transport"):
                playtest.configured_session(SimpleNamespace(session_config=session), None, {"sessionVariants": ["custom"]},
                                            {"variant": "custom"}, None, adapter)

    def test_transport_large_recording_round_trip_on_stdin(self):
        from play_pipe import run_driver
        initial = {"recording": [{"seat": "Front", "at": i / 1000, "action": "ADown"} for i in range(1800)]}
        child = ("import json; trial = json.loads(input()); print(json.dumps({'role':'Front'}), flush=True); "
                 "print(json.dumps({'result': [len(trial['recording']),input()]}))")
        result = run_driver([sys.executable, "-c", child], lambda r: r["role"], initial=initial)
        self.assertEqual(result, [1800, "Front"])

    def test_session_rejects_incompatible_axes(self):
        base = {"runtime": "lune", "clock": "fixed", "seats": {"one": {"controller": "fixed-policy"}}}
        for override in ({"observers": ["spectator"]}, {"clock": "realtime"}, {"agent": {"brain": "worker"}},
                         {"seats": {"one": {"controller": "recorded"}}}, {"observers": ["video-capture"]},
                         {"runtime": "studio"}, {"seats": {"one": {"controller": "human"}}}):
            with self.subTest(override=override), self.assertRaises(ValueError):
                SessionConfig.parse(base | override)

    def test_session_replays_actual_inputs_without_inference(self):
        folder = Path("games/tandem-rails/playtest")
        settings = playtest.read(folder / "fixed-session.json")
        with tempfile.TemporaryDirectory() as temp, patch.object(playtest, "run_agent") as inference:
            def run(name, settings):
                out = Path(temp) / name
                args = playtest.create_parser()
                adapter = play_studio_agent.load_adapter(folder)
                adapter.add_arguments(args)
                options = args.parse_args(["session", "tandem-rails", name, "--variant", "Hybrid", "--trial", "10"])
                SessionConfig.parse(settings).configure(options)
                config = playtest.read(folder / "config.json")
                trial = list(playtest.plan(folder, config, "Hybrid"))[10]
                playtest.configured_session(options, folder, config, trial, out, adapter)
                return next((out / "session").iterdir())

            original = run("original", settings)
            plain = run("plain", dict(settings, observers=[]))
            self.assertFalse((plain / "inputs.json").exists())
            expected = playtest.read(original / "result.json")
            self.assertEqual(expected, playtest.read(plain / "result.json"))
            self.assertTrue(playtest.read(original / "inputs.json")["inputs"])
            for role in ("Front", "Rear"):
                settings["seats"][role]["controller"] = "recorded"
            replay = run("replay", dict(settings, recording=str(original / "inputs.json")))
            self.assertEqual(playtest.read(original / "inputs.json"), playtest.read(replay / "inputs.json"))
            actual = playtest.read(replay / "result.json")
            for key in ("elapsed", "score", "clear", "lives", "coins", "hits", "heals"):
                self.assertEqual(expected[key], actual[key], key)
            seats = {"Front": {"controller": "cpu"}, "Rear": {"controller": "fixed-policy"},
                     "Cat": {"controller": "fixed-policy"}}
            mixed = run("mixed", dict(settings, seats=seats))
            inputs = playtest.read(mixed / "inputs.json")["inputs"]
            self.assertEqual(set(seats), {row["seat"] for row in inputs})
            playback = run("mixed-replay", dict(settings, recording=str(mixed / "inputs.json"),
                                                 seats={role: {"controller": "recorded"} for role in seats}))
            self.assertEqual(inputs, playtest.read(playback / "inputs.json")["inputs"])
            self.assertEqual(playtest.read(mixed / "metrics.json"), playtest.read(playback / "metrics.json"))
            inference.assert_not_called()

    def test_defense_and_human_controls(self):
        audit = runpy.run_path('games/tandem-rails/playtest/audit.py')
        turn = dict(role='Front', event='defend', view={'secondsLeft': 1.0}, budget=0.5,
                    actions=['Jump', 'Wait'], action='Jump')
        self.assertEqual([], audit['timing']([turn], 0)['newlyBlocked'])
        self.assertEqual([1], audit['timing']([turn], 0.6)['newlyBlocked'])
        sample = dict(turn, turn=1, reactionSeconds=0.3)
        result = audit['calibrate']([turn, turn], [sample, dict(sample, turn=2, action='Wait')])
        self.assertEqual(0.5, result['agreement'])
        self.assertEqual({'defend': 0.3}, result['suggestedSeconds'])
        for invalid in (dict(sample, role='Rear'), dict(sample, reactionSeconds=-1), dict(sample, view={})):
            with self.assertRaises(ValueError):
                audit['calibrate']([turn], [invalid])
    def test_persona_choice_passes_only_public_options_and_own_motive(self):
        request = dict(role="Rear", actions=["B", "A"], criteria={"A":"safe", "B":"hard", "C":"hidden"},
                       view={"lives": 1}, target="B", partnerMemory="secret")
        def ask(prompt, data, schema, limit):
            self.assertEqual(dict(role="Rear", observation={"lives":1}, motive="finish",
                                  options={"B":"hard", "A":"safe"}), data)
            self.assertEqual(["B", "A"], schema["properties"]["action"]["enum"])
            return {"action": "A"}
        self.assertEqual({"A":1, "B":0}, play_bench.persona_scores(
            SimpleNamespace(ask=ask), "rules", "finish", request))

    def test_partner_advice_only_enters_reconsideration(self):
        calls = []
        def ask(prompt, data, schema, limit):
            calls.append(data)
            return {"action": "B" if len(calls) == 1 else "A"}

        request = dict(role="Front", actions=["A", "B"], criteria={"A": "safe", "B": "hard"},
                       view={"lives": 1, "preference": "safe"})
        memory = dict(partnerTrust="reliable", reflection="slow turn", episodes=[request])
        result = play_bench.persona_scores(SimpleNamespace(ask=ask), "", "finish", request, memory)
        self.assertEqual({"lives": 1}, calls[0]["observation"])
        self.assertEqual({"reflection": "slow turn"}, calls[0]["experience"])
        self.assertEqual("B", calls[1]["ownChoice"])
        self.assertEqual("safe", calls[1]["partnerRecommendation"])
        self.assertEqual("reliable", calls[1]["partnerTrust"])
        self.assertEqual({"A": 1, "B": 0}, result)
        self.assertEqual("safe", request["view"]["preference"])

    def test_intent_probe_boundaries(self):
        folder = Path('games/tandem-rails/playtest')
        _, cases = play_bench.suite(folder)
        events = ('vote', 'choose')
        spec = play_bench.intent_spec(folder, cases, events)
        calls = []

        class Planner:
            def ask(self, prompt, data, schema, limit):
                calls.append(data)
                return {'priority': spec['expected']['low']}

        plans, checks = play_bench.preferences(cases, events, spec, Planner(), '')
        self.assertEqual(len(calls), len(plans))
        self.assertTrue(all(set(d) == {'role', 'motive', 'tradeoff'} for d in calls))
        self.assertTrue(any(not c['matched'] for c in checks))
        self.assertEqual(len(checks), len({(c['role'], c['condition']) for c in checks}))
        score = play_bench.reference('first')
        base = play_bench.measure(cases, score)
        for mode in play_bench.CONTROLS + ('generated',):
            rows = play_bench.measure(cases, score, strategic=events, probe=mode, spec=spec, plans=plans)
            for old, row in zip(base, rows):
                cond = row['condition']
                sent = row['sentStrategy']
                if row['request']['event'] not in events:
                    self.assertEqual(old['sentStrategy'], sent)
                elif mode == 'generated':
                    self.assertEqual(sent['intent']['priority'], spec['expected']['low'])
                elif cond in ('low', 'high'):
                    self.assertNotIn('previousAction', sent)
                    self.assertEqual(row['sentQuestion'] != old['sentQuestion'], mode in ('question', 'combined'))
                    self.assertEqual(row['sentCriteria'] != old['sentCriteria'], mode in ('effects', 'combined'))
                    self.assertEqual(row['sentView'], old['sentView'])
                    self.assertEqual(sent['objective'], 'Play this round.')
                    self.assertEqual('intent' in sent, mode != 'neutral')
                else:
                    self.assertEqual(old['sentStrategy'], sent)

    def test_intent_controls_cannot_be_compared_to_natural_goals(self):
        with self.assertRaisesRegex(ValueError, 'different intent controls'):
            play_bench.compare({'intentProbe': 'neutral'}, {})

    def test_intent_benchmark_plans_once_per_role_and_motive_without_case_data(self):
        _, cases = play_bench.suite(Path('games/tandem-rails/playtest'))
        calls = []

        class Planner:
            def ask(self, prompt, data, schema, limit):
                calls.append(data)
                return {'intent': data['role'] + ':' + data['motive']}

        events = ('vote', 'choose')
        rows = play_bench.measure(cases, play_bench.reference('first'), strategic=events, planner=Planner())
        expected = set()
        for row in rows:
            req = row['request']
            self.assertEqual(row['scorer'], 'lower')
            if req['event'] in events:
                key = (req['role'], row['strategy']['objective'])
                expected.add(key)
                self.assertEqual(row['sentStrategy']['intent'], ':'.join(key))
            else:
                self.assertNotIn('intent', row['sentStrategy'])
        self.assertCountEqual(calls, [dict(role=r, motive=m, current=None, recent=[]) for r, m in expected])

    def test_benchmark_split_and_sampling_keep_reflex_inputs_fixed(self):
        folder = Path("games/tandem-rails/playtest")
        _, cases = play_bench.suite(folder)
        events = play_contract.strategic_events(folder, ["Front", "Rear"])
        lower = play_bench.reference("first")
        upper = play_bench.reference("wait")
        rows = play_bench.measure(cases, lower, strategic=events, upper=upper)
        for row in rows:
            strategic = row["request"]["event"] in ("vote", "choose")
            self.assertEqual(row["scorer"] == "upper", strategic)
            self.assertEqual(row["selected"] == "Wait", strategic)

        def uniform(rules, strategy, request):
            return {a: 1 / len(request["actions"]) for a in request["actions"]}

        sampled = play_bench.measure(cases, uniform, strategic=events, sample="strategic", seed=0)
        picks = {}
        for row in sampled:
            if row["request"]["event"] in events:
                self.assertTrue(row["sampled"])
                self.assertEqual(picks.setdefault(row["step"], row["selected"]), row["selected"])
            else:
                self.assertFalse(row["sampled"])
                self.assertEqual(row["selected"], row["request"]["actions"][0])

    def test_persona_priorities_leave_controls_untouched(self):
        folder = Path("games/tandem-rails/playtest")
        _, cases = play_bench.suite(folder)
        factor = play_contract.read(folder / "factors.json")["route-priorities"]
        play_bench.validate_factor(cases, factor)
        rows = play_bench.measure(cases, play_bench.reference("first"), factor=factor)
        for row in rows:
            applies = row["condition"].startswith("persona:") and row["request"]["event"] == "vote"
            self.assertEqual("priority" in row["sentStrategy"], applies)
        policy = play_bench.experiments(folder, cases)["persona"]
        candidate = [dict(r, selected="PreferRecover") if r["condition"] == "persona:novice-adult"
                     and r["request"]["event"] == "vote" else r for r in rows]
        self.assertEqual(play_bench.evaluate_policy(rows, candidate, policy)[0], "PASS")

    def test_fault_removes_only_sent_observation(self):
        folder = Path("games/tandem-rails/playtest")
        _, cases = play_bench.suite(folder)
        fault = play_contract.read(folder / "factors.json")["hide-lane"]
        play_bench.validate_factor(cases, fault)
        rows = play_bench.measure(cases, play_bench.reference("first"), factor=fault)
        for row in rows:
            if row["request"]["event"] == "track":
                self.assertIn("nextLane", row["request"]["view"])
                self.assertNotIn("nextLane", row["sentView"])
            else:
                self.assertEqual(row["sentView"], row["request"]["view"])
        with self.assertRaisesRegex(ValueError, "observed field"):
            play_bench.validate_factor(cases, dict(fault, value="unavailable"))

    def test_sign_test_groups_repeated_observations_and_omits_ties(self):
        before = {f"s{i}/{j}": 0 for i in range(7) for j in range(8)}
        after = {k: int(not k.startswith("s6/")) for k in before}
        report = play_bench.paired_stats(before, after)
        self.assertEqual(report["nonTiedScenarios"], 6)
        self.assertEqual(report["twoSidedSignP"], 2 / 64)
        self.assertIsNone(play_bench.paired_stats(before, before)["twoSidedSignP"])

    def test_experiment_primary_is_not_a_guardrail_gain(self):
        _, cases = play_bench.suite(Path("games/tandem-rails/playtest"))
        policies = play_bench.experiments(Path("games/tandem-rails/playtest"), cases)
        wait = play_bench.measure(cases, play_bench.reference("wait"))
        fixed = [dict(r, selected=r["judge"]["accept"][0]) if r["request"]["event"] == "steer"
                 else r for r in wait]
        self.assertEqual(play_bench.evaluate_policy(wait, fixed, policies["steering"])[0], "PASS")
        self.assertEqual(play_bench.evaluate_policy(wait, fixed, policies["goals"])[0], "INCONCLUSIVE")
        self.assertEqual(play_bench.evaluate_policy(fixed, wait, policies["goals"])[0], "FAIL")
        with self.assertRaisesRegex(ValueError, "no matching"):
            play_bench.experiment_scores(wait, dict(policies["goals"], primary="accept:vote"))

    def test_benchmark_factor_changes_only_sent_question(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp) / "playtest"
            (folder.parent / "phase.toml").touch()
            play_contract.init(folder)
            _, cases = play_bench.suite(folder)
            original = play_bench.digest(cases)
            factor = dict(event="match", field="question", value="Which shape do you see?")
            play_bench.validate_factor(cases, factor)
            received = []

            def score(rules, strategy, request):
                received.append(request["question"])
                return play_bench.reference("first")(rules, strategy, request)

            play_bench.measure(cases, score, factor=factor)
            self.assertEqual(received, [factor["value"]] * len(cases))
            self.assertEqual(original, play_bench.digest(cases))
            with self.assertRaisesRegex(ValueError, "same actions"):
                play_bench.validate_factor(cases, dict(factor, field="criteria", value={"Wait": "skip"}))

    def test_benchmark_public_inputs_and_controlled_history(self):
        _, cases = play_bench.suite(Path("games/tandem-rails/playtest"))
        calls = []

        def score(rules, strategy, request):
            self.assertEqual(set(request), {"role", "event", "view", "question", "actions", "criteria"})
            self.assertFalse({"judge", "accept", "target", "condition"} & strategy.keys())
            calls.append(strategy)
            return play_bench.reference("first")(rules, strategy, request)

        rows = play_bench.measure(cases, score, blind=True)
        self.assertEqual(len(rows), len(calls))
        for row, strategy in zip(rows, calls):
            self.assertNotIn("objective", strategy)
            self.assertEqual("previousAction" in strategy, row["step"] in ("partner/1", "partner/2"))
        report = play_bench.metrics(rows)
        self.assertEqual(report["goalEffect"], 0)
        self.assertEqual(len(report["personaChoices"]), 6)
        self.assertEqual(play_bench.harness(cases)["detectedRegressions"], {"first": "FAIL", "wait": "FAIL"})

    def test_benchmark_template_regression_and_pairing(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp) / "playtest"
            (folder.parent / "phase.toml").touch()
            play_contract.init(folder)
            spec, cases = play_bench.suite(folder)

            def sample(kind):
                rows = play_bench.measure(cases, play_bench.reference(kind))
                return dict(protocol="v1", rows=rows, traceHash=play_bench.digest(rows))

            first, wait = sample("first"), sample("wait")
            self.assertEqual(play_bench.compare(first, first)["verdict"], "INCONCLUSIVE")
            self.assertEqual(play_bench.compare(wait, first)["verdict"], "PASS")
            self.assertEqual(play_bench.compare(first, wait)["verdict"], "FAIL")
            with self.assertRaisesRegex(ValueError, "different benchmark"):
                play_bench.compare(first, dict(wait, protocol="v2"))
            wait["rows"].reverse()
            with self.assertRaisesRegex(ValueError, "corrupt"):
                play_bench.compare(first, wait)
            wait["traceHash"] = play_bench.digest(wait["rows"])
            with self.assertRaisesRegex(ValueError, "unmatched"):
                play_bench.compare(first, wait)
            spec["scenarios"]["switch"]["steps"][0]["view"]["answer"] = "Circle"
            (folder / "benchmark.json").write_text(json.dumps(spec), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "public view"):
                play_bench.suite(folder)

    def make_fixture(self, root: Path):
        folder = root / "playtest"
        folder.mkdir()
        for name in ("x", "y"):
            (folder / f"{name}.json").write_text("{}", encoding="utf-8")
        return folder, {"roles": ["A", "B"], "personas": ["x", "y"], "offsets": [0, 0.1]}

    def test_game_contract_example(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp) / "example" / "playtest"
            folder.parent.mkdir()
            (folder.parent / "phase.toml").write_text('current_phase="phase1_greybox"')
            play_contract.init(folder)
            with self.assertRaises(ValueError):
                play_contract.init(folder)
            config = play_contract.read(folder / "config.json")
            play_contract.doctor(folder, config, PRESETS, plan)
            trial = next(plan(folder, config, "Example"))
            events = play_contract.load(folder, config["roles"])

            def answer(request):
                data, labels = play_contract.encode(events, request)
                self.assertEqual(set(data["view"]), {"visible shape"})
                return labels["option1"]

            result = exchange(folder / "agent.luau", trial, answer)
            self.assertFalse(result["clear"])
            self.assertEqual(result["score"], 1)
            config["flows"]["choice"]["trial"] = 1
            with self.assertRaises(ValueError):
                play_contract.doctor(folder, config, PRESETS, plan)

    def test_semantic_choice_is_role_scoped_and_preserves_controls(self):
        events = play_contract.load(Path("games/tandem-rails/playtest"), ["Front", "Rear"])
        req = dict(role="Rear", event="steer", actions=["Wait", "GoRight"], view={"ping": "→ 右", "nextLane": "Left"})

        def score(rules, strategy, data):
            self.assertEqual(data["view"], {"partner direction": "Right"})
            self.assertNotIn("GoRight", str(data))
            self.assertEqual(strategy, "goal")
            return {"option1": 0.8, "option2": 0.2}

        classify = play_contract.semantic_scorer(events, score)
        self.assertEqual(classify("", "goal", req), {"Wait": 0.8, "GoRight": 0.2})
        for change in [dict(role="Front"), dict(actions=["Wait", "PingLeft"]), dict(actions=["Wait", "Wait"])]:
            with self.assertRaises(ValueError):
                classify("", "goal", dict(req, **change))

    def test_generic_notes_do_not_infer_game_rules_from_action_names(self):
        trial = dict(id='a',team={'Pilot':'first'})
        events = [dict(role='Pilot',kind=k,at=1,value='Left') for k in ('decisionInput','input')]
        note = basic_note(trial,'Pilot',events,False,0)
        self.assertNotIn('合図',note['observation']+note['suggestion'])
        self.assertIn('実入力1回',note['observation'])

    def test_plan_is_ordered_role_product_with_self_teams(self):
        with tempfile.TemporaryDirectory() as temp:
            folder, config = self.make_fixture(Path(temp))
            trials = list(plan(folder, config))
        self.assertEqual(8, len(trials))
        self.assertEqual(8, len({trial["id"] for trial in trials}))
        self.assertEqual(
            [
                ("x", "x"), ("x", "x"),
                ("x", "y"), ("x", "y"),
                ("y", "x"), ("y", "x"),
                ("y", "y"), ("y", "y"),
            ],
            [(trial["team"]["A"], trial["team"]["B"]) for trial in trials],
        )
        self.assertEqual([0, 0.1] * 4, [trial["offset"] for trial in trials])
        self.assertIn(("x", "x"), {(trial["team"]["A"], trial["team"]["B"]) for trial in trials})
        self.assertIn(("y", "y"), {(trial["team"]["A"], trial["team"]["B"]) for trial in trials})

    def test_variant_comparison_requires_matching_conditions_and_actual_mode(self):
        with tempfile.TemporaryDirectory() as temp, redirect_stdout(io.StringIO()):
            root = Path(temp)
            folder, config = self.make_fixture(root)
            for mode in ("Classic", "Routes"):
                trial = next(plan(folder, config, mode))
                run = root / mode / trial["id"]
                run.mkdir(parents=True)
                (run.parent / "plan.json").write_text(json.dumps([trial]), encoding="utf-8")
                for role in trial["team"]:
                    self.write_seat(run, trial, role, client=role)
                    path = run / f"{role}.json"
                    seat = json.loads(path.read_text(encoding="utf-8"))
                    seat["result"]["mode"] = mode
                    seat["result"]["bonusScore"] = 100 if mode == "Routes" else 0
                    path.write_text(json.dumps(seat), encoding="utf-8")
            report = live_report([trial], root / "Routes", root / "Classic")
            self.assertEqual(0, report["delta"]["all"]["meanScore"])
            self.assertEqual(-100, report["delta"]["all"]["meanBaseScore"])
            self.assertEqual(100, report["delta"]["all"]["meanBonusScore"])
            with self.assertRaisesRegex(ValueError, "distinct explicit variants"):
                live_report([trial], root / "Routes", root / "Routes")
            baseline_path = root / "Classic" / trial["id"] / "A.json"
            baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
            baseline["result"]["mode"] = "Routes"
            baseline_path.write_text(json.dumps(baseline), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "completed Studio trials"):
                live_report([trial], root / "Routes", root / "Classic")
            with self.assertRaisesRegex(ValueError, "different trial plans"):
                live_report([dict(trial, offset=1)], root / "Routes", root / "Classic")
            seat["result"]["mode"] = "Classic"
            path.write_text(json.dumps(seat), encoding="utf-8")
            self.assertFalse(live_report([trial], root / "Routes")["completed"])

    def test_incomplete_and_mismatched_live_seats_never_count(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            folder, config = self.make_fixture(root)
            trials = list(plan(folder, config))[:2]
            out = root / "studio"

            incomplete = trials[0]
            incomplete_run = out / incomplete["id"]
            incomplete_run.mkdir(parents=True)
            self.write_seat(incomplete_run, incomplete, "A", client="client-a")

            mismatched = trials[1]
            mismatched_run = out / mismatched["id"]
            mismatched_run.mkdir(parents=True)
            self.write_seat(mismatched_run, mismatched, "A", client="client-a", score=100)
            self.write_seat(mismatched_run, mismatched, "B", client="client-b", score=200)

            with redirect_stdout(io.StringIO()):
                live_report(trials, out)
            report = json.loads((out / "studio.json").read_text(encoding="utf-8"))

        self.assertEqual([], report["completed"])
        self.assertEqual(dict(completed=0, planned=2, partial=True), report["coverage"])
        self.assertEqual({trials[0]["id"], trials[1]["id"]}, {row["id"] for row in report["pending"]})

    def test_bad_feedback_does_not_discard_results_or_partner_evidence(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            folder, config = self.make_fixture(root)
            trials = list(plan(folder, config))[:2]
            trial = trials[0]
            run = root / trial["id"]
            run.mkdir()
            for role in trial["team"]:
                self.write_seat(run, trial, role, client=role)
            note = dict(role="B", persona="x", observation="hit", suggestion="warn earlier", evidenceSeconds=[1])
            (run / "B.feedback.json").write_text(json.dumps(note), encoding="utf-8")
            for invalid in ("{", json.dumps(dict(note, role="A", evidenceSeconds=[99]))):
                (run / "A.feedback.json").write_text(invalid, encoding="utf-8")
                with redirect_stdout(io.StringIO()):
                    report = live_report(trials, root)
                self.assertEqual(1, report["summary"]["all"]["rounds"])
                self.assertEqual(1, len(report["pending"]))
                self.assertEqual({trial["id"] + "/B": note}, report["feedback"])
                self.assertEqual([trial["id"] + "/A"], list(report["feedbackErrors"]))
                self.assertEqual({trial['id'] + '/A', trial['id'] + '/B'}, set(report['automaticFeedback']))
                self.assertIn('warn earlier', (root / 'feedback.md').read_text(encoding='utf-8'))
                self.assertEqual(note, json.loads((run / 'B.feedback.json').read_text(encoding='utf-8')))

    def test_summary_weights_hazards_and_counts_self_team_persona_once(self):
        self_team = {"team": {"A": "x", "B": "x"}}
        mixed_team = {"team": {"A": "x", "B": "y"}}
        records = [
            (self_team, {"clear": True, "score": 100, "hits": 1, "hazards": 2}),
            (mixed_team, {"clear": False, "score": 0, "hits": 0, "hazards": 8}),
        ]
        report = summary(records)
        self.assertAlmostEqual(0.1, report["all"]["hitRate"])
        self.assertEqual(2, report["persona/x"]["rounds"])

    def test_studio_compares_only_matching_completed_trials(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            folder, config = self.make_fixture(root)
            trials = list(plan(folder, config))[:2]
            for name, trial in zip(('before', 'after'), trials):
                run = root / name / trial['id']
                run.mkdir(parents=True)
                for role in trial['team']:
                    self.write_seat(run, trial, role, client=role)
                self.assertEqual(1, len(live_report(trials, root / name)['completed']))
            with self.assertRaises(ValueError):
                live_report(trials, root / 'after', root / 'before')

    def test_live_resumes_seat_and_collects_without_rearming(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            folder, config = self.make_fixture(root)
            real = Path(__file__).resolve().parents[1] / 'games/tandem-rails/playtest'
            for name in ('client.luau', 'policy.luau'):
                (folder / name).write_bytes((real / name).read_bytes())
            trial = list(plan(folder, config))[0]
            out = root / 'studio'
            out.mkdir()
            run = out / trial['id']
            run.mkdir()
            for seat_role, player in (('A', 'Player1'), ('B', 'Player2')):
                marker = {'client': seat_role, 'player': player, 'trial': trial}
                (run / f'{seat_role}.ready').write_text(json.dumps(marker), encoding='utf-8')
            (run / 'B.png').write_bytes(b'png')

            payload_run = root / 'payload'
            payload_run.mkdir()
            self.write_seat(payload_run, trial, 'A', client='A')
            payload = json.loads((payload_run / 'A.json').read_text(encoding='utf-8'))
            del payload['trial']
            del payload['client']

            def connection(responses):
                mcp_call = AsyncMock(side_effect=responses)

                @asynccontextmanager
                async def fake_connect():
                    yield mcp_call

                return fake_connect, mcp_call

            args = SimpleNamespace(mode='seat', run='pilot', role='A', client='A', view='TandemView', restart='Restart')
            fake, mcp_call = connection(['requested', 'running', json.dumps(payload), b'png'])
            with patch('playtest.connect', fake):
                asyncio.run(live(args, folder, trial, out))

            lua_calls = [c.kwargs['code'] for c in mcp_call.call_args_list if c.args[0] == 'execute_luau']
            self.assertEqual(3, len(lua_calls))
            self.assertIn('if log:GetAttribute("Requested") then return "requested" end;', lua_calls[0])
            self.assertLess(lua_calls[0].index('GetAttribute("Requested")'), lua_calls[0].index('dispatch'))
            self.assertIn('return if log.Value~="" or log:GetAttribute("Started") then "running"', lua_calls[1])
            self.assertFalse(any('local start=' in code or 'JSONDecode' in code for code in lua_calls))
            saved = json.loads((run / 'A.json').read_text(encoding='utf-8'))
            self.assertEqual(trial, saved['trial'])
            self.assertEqual('A', saved['client'])
            self.assertEqual(payload['player'], saved['player'])
            self.assertEqual(b'png', (run / 'A.png').read_bytes())
            automatic = json.loads((run / 'A.auto.json').read_text(encoding='utf-8'))
            self.assertEqual('A', automatic['role'])
            self.assertEqual('x', automatic['persona'])

            (run / 'A.json').unlink()
            (run / 'A.png').unlink()
            (run / 'A.auto.json').unlink()
            args.mode = 'collect'
            fake, mcp_call = connection([json.dumps(payload), b'png'])
            with patch('playtest.connect', fake):
                asyncio.run(live(args, folder, trial, out))

            invocations = [c.args[0] for c in mcp_call.call_args_list]
            self.assertEqual(['execute_luau', 'screen_capture'], invocations)
            poll_code = mcp_call.call_args_list[0].kwargs['code']
            self.assertIn('GetAttribute("Trial")', poll_code)
            self.assertNotIn('TandemView', poll_code)
            self.assertNotIn('dispatch', poll_code)
            self.assertEqual('A', json.loads((run / 'A.json').read_text(encoding='utf-8'))['client'])
            self.assertEqual(b'png', (run / 'A.png').read_bytes())
            regenerated = json.loads((run / 'A.auto.json').read_text(encoding='utf-8'))
            self.assertEqual('A', regenerated['role'])
            self.assertEqual('x', regenerated['persona'])

    def test_replay_refreshes_existing_results_without_rerunning(self):
        with tempfile.TemporaryDirectory() as temp, redirect_stdout(io.StringIO()):
            root = Path(temp)
            folder, config = self.make_fixture(root)
            config.update(sources=[], driver='unused')
            trial = list(plan(folder, config))[0]
            out = root / 'replay-out'
            out.mkdir()
            result = {
                'id': trial['id'],
                'clear': False,
                'score': 10,
                'hits': 1,
                'hazards': 1,
                'events': [
                    {'role': 'A', 'at': 1, 'kind': 'input', 'value': 'go'},
                    {'role': 'B', 'at': 2, 'kind': 'read', 'value': 'next'},
                ],
            }
            (out / f"{trial['id']}.json").write_text(json.dumps(result), encoding='utf-8')
            with patch('playtest.subprocess.run') as subprocess_run:
                replay(folder, config, [trial], out, None)
            subprocess_run.assert_not_called()
            exported = json.loads((out / 'feedback.json').read_text(encoding='utf-8'))
            automatic = exported['automaticFeedback']
            self.assertEqual({trial['id'] + '/A', trial['id'] + '/B'}, set(automatic))
            self.assertEqual([1], automatic[trial['id'] + '/A']['evidenceSeconds'])
            self.assertEqual([2], automatic[trial['id'] + '/B']['evidenceSeconds'])
            self.assertIn('失敗', (out / 'feedback.md').read_text(encoding='utf-8'))

    def test_autonomous_round_uses_only_seat_inputs(self):
        folder = Path("games/tandem-rails/playtest")
        config = json.loads((folder / "config.json").read_text(encoding="utf-8"))
        trial = next(plan(folder, config, "Hybrid"))
        decision_events = play_contract.load(folder, config["roles"])

        def play(wrong):
            seen = []

            def respond(req):
                view, role = req["view"], req["role"]
                hidden = "nextLane" if role == "Rear" else "attack"
                self.assertNotIn(hidden, view)
                seen.append(req["event"])
                if req["event"] == "track":
                    return "Ping" + view["nextLane"]
                if req["event"] == "steer":
                    if wrong:
                        return "GoRight"
                    return {"← 左": "GoLeft", "→ 右": "GoRight", "↑ 中央": "GoCenter"}[view["ping"]]
                if req["event"] == "cat":
                    return "PingJump" if view["attack"] == "Tackle" else "PingGuard"
                if req["event"] == "defend":
                    delay = req["budget"]
                    seconds_left = view["secondsLeft"]
                    windows = req["actionWindows"]
                    late_start = max(delay, seconds_left - 0.4)
                    self.assertAlmostEqual(late_start, windows["JumpLate"]["start"])
                    self.assertAlmostEqual(late_start, windows["GuardLate"]["start"])
                    self.assertAlmostEqual(delay, windows["Jump"]["start"])
                    encoded, _ = play_contract.encode(decision_events, req)
                    self.assertNotIn("actionWindows", encoded)
                    self.assertNotIn("JumpLate", str(encoded["criteria"]))
                    late = windows["JumpLate"]
                    end = late["start"] + late["duration"]
                    if seconds_left - 0.4 >= delay:
                        self.assertAlmostEqual(0.4, seconds_left - late["start"])
                        self.assertIn("starts 400 ms before impact, ends 450 ms after impact",
                                      encoded["criteria"]["option3"])
                    else:
                        def relative(value):
                            direction = "before" if value <= seconds_left else "after"
                            return f"{abs(value - seconds_left) * 1000:.0f} ms {direction} impact"

                        expected = f"starts {relative(late['start'])}, ends {relative(end)}"
                        self.assertIn(expected, encoded["criteria"]["option3"])

                    absolute_events = json.loads(json.dumps(decision_events))
                    del absolute_events["defend"]["windowTarget"]
                    del absolute_events["defend"]["targetLabel"]
                    absolute, _ = play_contract.encode(absolute_events, req)
                    timing = f"(active [{late['start']:.3f}, {end:.3f}) s)"
                    self.assertIn(timing, absolute["criteria"]["option3"])
                    missing = dict(req, view={k: v for k, v in view.items() if k != "secondsLeft"})
                    with self.assertRaises(ValueError):
                        play_contract.encode(decision_events, missing)

                    def invalid_timing(**changes):
                        invalid = dict(req)
                        invalid["actionWindows"] = {k: dict(v) for k, v in windows.items()}
                        invalid["actionWindows"]["Jump"].update(changes)
                        with self.assertRaises(ValueError):
                            play_contract.encode(decision_events, invalid)

                    invalid_timing(start=-0.1)
                    invalid_timing(start=math.nan)
                    invalid_timing(duration=-0.1)
                    invalid_timing(duration=math.inf)
                    if wrong:
                        return "Wait"
                    return "JumpLate" if "ジャンプ" in view["ping"] else "GuardLate"
                if req["event"] == "vote":
                    return "PreferRecover"
                self.assertEqual("choose", req["event"])
                self.assertEqual("Recover", view["preference"])
                return "ChooseSteady"

            return exchange(folder / "agent.luau", trial, respond), seen

        good, seen = play(False)
        bad, _ = play(True)
        self.assertTrue(good["clear"])
        self.assertFalse(bad["clear"])
        self.assertEqual(3, seen.count("choose"))
        self.assertEqual(["Steady"] * 3, [e["value"] for e in good["events"] if e["kind"] == "course"])
        self.assertGreater(good["score"], bad["score"])

    def test_agent_response_validation_rejects_invalid_shapes(self):
        schema = obj(action=dict(type="string", enum=["Wait", "Jump"]), intent=TEXT)
        validate(dict(action="Wait", intent="待機する"), schema)
        invalid = [
            dict(action="Left", intent="左へ"),
            dict(action="Wait", intent=" "),
            dict(action="Wait"),
            dict(action="Wait", intent="待機する", extra=True),
        ]
        for value in invalid:
            with self.subTest(value=value), self.assertRaises(ValueError):
                validate(value, schema)


    def test_agent_target_and_overall_are_separate(self):
        before = dict(player='Rear', target=dict(axis='decision', direction='decrease'),
                      dimensions={'decision': {'score': 4}}, overall={'score': 2})
        for demand, overall, accepted in [(3, 2, False), (4, 4, False), (3, 3, True)]:
            after = dict(player='Rear', dimensions={'decision': {'score': demand}}, overall={'score': overall})
            self.assertEqual(accepted, compare(before, after)['accepted'])


    def test_worker_mailbox_roundtrip_close_and_done(self):
        with tempfile.TemporaryDirectory() as temp:
            box = Mailbox(Path(temp) / "front")
            schema = {"type": "object"}
            answer = dict(action="Wait", intent="待機する")
            with ThreadPoolExecutor(max_workers=2) as pool:
                ask_future = pool.submit(box.ask, "system", {"step": 1}, schema, 32)
                question = next_question(box.path, timeout=2)
                self.assertEqual("system", question["system"])
                self.assertEqual({"step": 1}, question["data"])
                self.assertEqual(schema, question["schema"])
                reply_future = pool.submit(next_question, box.path, question["id"], answer, 2)
                self.assertEqual(answer, ask_future.result(timeout=2))
                box.close()
                self.assertTrue(reply_future.result(timeout=2)["done"])

    def test_worker_mailbox_rejects_stale_tokens_and_separates_roles(self):
        with tempfile.TemporaryDirectory() as temp:
            front = Mailbox(Path(temp) / "front")
            rear = Mailbox(Path(temp) / "rear")
            with ThreadPoolExecutor(max_workers=4) as pool:
                front_ask = pool.submit(front.ask, "front", {}, {}, 32)
                rear_ask = pool.submit(rear.ask, "rear", {}, {}, 32)
                front_question = next_question(front.path, timeout=2)
                rear_question = next_question(rear.path, timeout=2)
                self.assertNotEqual(front_question["id"], rear_question["id"])
                with self.assertRaises(ValueError):
                    next_question(rear.path, front_question["id"], dict(action="Wait"), timeout=2)
                self.assertFalse((rear.path / (front_question["id"] + ".claim")).exists())

                front_reply = pool.submit(
                    next_question, front.path, front_question["id"], dict(role="front"), 2
                )
                self.assertEqual(dict(role="front"), front_ask.result(timeout=2))
                self.assertFalse(rear_ask.done())

                rear_reply = pool.submit(
                    next_question, rear.path, rear_question["id"], dict(role="rear"), 2
                )
                self.assertEqual(dict(role="rear"), rear_ask.result(timeout=2))
                front.close()
                rear.close()
                self.assertTrue(front_reply.result(timeout=2)["done"])
                self.assertTrue(rear_reply.result(timeout=2)["done"])


    def test_choice_requires_every_legal_label(self):
        def score(tokens):
            rows = [dict(token=k, prob=p) for k, p in tokens]
            return distribution(dict(truncated=False, tokens_predicted=1, completion_probabilities=[dict(top_probs=rows)]), ['Move', 'Wait'])
        self.assertEqual(score([('B', 0.8), ('A', 0.2)]), {'Move': 0.2, 'Wait': 0.8})
        for tokens in [[('A', 1)], [('A', .5), ('A', .5)], [('A', .5), ('B', .1)], [('A', 1), ('The', 0)]]:
            with self.assertRaises(ValueError):
                score(tokens)

    def test_worker_mailbox_response_gets_next_question_then_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            box = Mailbox(Path(temp) / "front")

            def produce():
                with box:
                    box.ask("first", {}, {}, 32)
                    box.ask("second", {}, {}, 32)
                    raise RuntimeError("worker stack failed")

            with ThreadPoolExecutor(max_workers=3) as pool:
                producer = pool.submit(produce)
                first = next_question(box.path, timeout=2)
                second_reply = pool.submit(next_question, box.path, first["id"], dict(step=1), 2)
                second = second_reply.result(timeout=2)
                self.assertNotEqual(first["id"], second["id"])
                self.assertEqual("second", second["system"])

                failure_reply = pool.submit(next_question, box.path, second["id"], dict(step=2), 2)
                failure = failure_reply.result(timeout=2)
                self.assertTrue(failure["failed"])
                self.assertFalse(failure["done"])
                with self.assertRaisesRegex(RuntimeError, "worker stack failed"):
                    producer.result(timeout=2)

    def test_worker_publish_retries_windows_replace_contention(self):
        with tempfile.TemporaryDirectory() as temp:
            target = Path(temp) / "question.json"
            real_replace = Path.replace
            calls = 0

            def flaky_replace(self, destination):
                nonlocal calls
                calls += 1
                if calls == 1:
                    raise PermissionError("locked by reader")
                return real_replace(self, destination)

            with patch.object(Path, "replace", flaky_replace):
                publish(target, {"ok": True})
            self.assertEqual(2, calls)
            self.assertEqual({"ok": True}, json.loads(target.read_text(encoding="utf-8")))


    def test_agent_presets_resolve_and_reject_conflicting_overrides(self):
        for preset, expected in PRESETS.items():
            args = SimpleNamespace(mode="agent", preset=preset, brain=None, decision=None, clock=None)
            resolve_preset(args)
            self.assertEqual(expected, (args.brain, args.decision, args.clock, args.observation))

        args = SimpleNamespace(mode="agent", preset=None, brain=None, decision=None, clock=None)
        resolve_preset(args)
        self.assertEqual(("local", "direct", "paused", "data"),
                         (args.brain, args.decision, args.clock, args.observation))

        for field, value in (("brain", "worker"), ("decision", "choice"), ("clock", "realtime")):
            args = SimpleNamespace(mode="agent", preset="worker-direct", brain=None, decision=None, clock=None)
            setattr(args, field, value)
            with self.subTest(conflict=field), self.assertRaises(ValueError):
                resolve_preset(args)
        args = SimpleNamespace(mode="replay", preset="worker-direct", brain=None, decision=None, clock=None)
        with self.assertRaises(ValueError):
            resolve_preset(args)

    def test_visual_renderer_draws_all_events_without_using_hidden_cues(self):
        visual = load_visual(Path('games/tandem-rails/playtest'))
        req = {'role':'Front','actions':['Wait'],'view':{'nextLane':'Left'},'question':'hidden'}
        path = Path('frame.png')
        self.assertEqual(visual_input(req,path,False),dict(role='Front',actions=['Wait'],image=str(path.resolve())))
        self.assertEqual(visual_input(req,path,True)['view'],req['view'])
        self.assertEqual(visual.ping_name('ジャンプ！'),'Jump')
        self.assertEqual(visual.ping_name('ガード！'),'Guard')
        base = dict(elapsed=12.3, lives=4, score=1250, level=3, combo=2,
                    lane="Center", course="Steady", segment=1)
        offers = {
            "Risk": dict(level=4, coinsPerNormalRow=2, healingRows=0),
            "Steady": dict(level=3, coinsPerNormalRow=1, healingRows=1),
            "Recover": dict(level=2, coinsPerNormalRow=1, healingRows=2),
        }

        def request(role, event, **extra):
            return dict(role=role, event=event, view=dict(base, **extra))

        cases = [
            ("start", dict(role="Front", event="start", view=dict(elapsed=0, lives=5, score=0,
                                                                   level=3, combo=0, lane="Center"))),
            ("track", request("Front", "track", nextLane="Left", bonusLane="Right", recoveryLane="Center")),
            ("return", request("Front", "return", returnAt=18.5)),
            ("steer", request("Rear", "steer", ping="← 左")),
            ("cat-tackle", request("Rear", "cat", attack="Tackle")),
            ("cat-punch", request("Rear", "cat", attack="Punch")),
            ("defend", request("Front", "defend", ping="ジャンプ", secondsLeft=1.2)),
            ("vote", request("Rear", "vote", offers=offers)),
            ("choose", request("Front", "choose", offers=offers, preference="Recover")),
        ]
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for name, req in cases:
                path = root / f"{name}.png"
                self.assertIsNone(visual.render(path, "Hybrid", req), name)
                with Image.open(path) as image:
                    self.assertEqual((960, 540), image.size, name)
                    self.assertEqual("PNG", image.format, name)

            front = cases[1][1]
            front_hidden = dict(front, view=dict(front["view"], attack="Punch"))
            visual.render(root / "front.png", "Hybrid", front)
            visual.render(root / "front-hidden.png", "Hybrid", front_hidden)
            self.assertEqual((root / "front.png").read_bytes(), (root / "front-hidden.png").read_bytes())

            rear = cases[4][1]
            rear_hidden = dict(rear, view=dict(rear["view"], nextLane="Left", bonusLane="Right",
                                               recoveryLane="Center", returnAt=18.5))
            visual.render(root / "rear.png", "Hybrid", rear)
            visual.render(root / "rear-hidden.png", "Hybrid", rear_hidden)
            self.assertEqual((root / "rear.png").read_bytes(), (root / "rear-hidden.png").read_bytes())


    def test_choice_uses_strategy_and_does_not_rewrite_model_action(self):
        plans = iter(['first','second'])
        def classify(rules, strategy, request):
            return {'Wait':.9, 'Go':.1} if strategy=='first' else {'Wait':.1,'Go':.9}
        runtime = ChoiceRuntime(0,'rules',False,lambda *args:next(plans),classify)
        self.addCleanup(runtime.close)
        runtime.start(['seat'])
        req = dict(role='seat',view={'elapsed':1},actions=['Go','Wait'])
        self.assertEqual(runtime.act(req,[])['action'],'Wait')
        self.assertEqual(runtime.act(dict(req,replan=True),[])['action'],'Go')
        runtime.scorer = lambda *args: {'Unknown':1.0}
        with self.assertRaises(ValueError):
            runtime.act(req,[])

    def test_realtime_late_start_skips_scoring(self):
        calls = []

        def classify(rules, strategy, request):
            calls.append(request)
            return {"Wait": 1.0}

        runtime = ChoiceRuntime(0, "rules", True, lambda *args: "goal", classify)
        self.addCleanup(runtime.close)
        runtime.start(["seat"])
        runtime.origin -= 10
        req = dict(role="seat", view={"elapsed": 1}, actions=["Wait"], budget=0.5)
        turn = runtime.act(req, [])
        self.assertEqual([], calls)
        self.assertEqual("Wait", turn["action"])
        self.assertTrue(turn["missedDeadline"])
        self.assertEqual("lateStart", turn["deadlineCause"])
        self.assertIsNone(turn["probabilities"])
        self.assertGreater(turn["startLagSeconds"], 8)

    def test_realtime_prewarm_uses_only_long_idle_gap(self):
        def run(elapsed, warmup):
            now = [0.0]

            def monotonic():
                return now[0]

            def sleep(seconds):
                now[0] += seconds

            runtime = ChoiceRuntime(0, "rules", True, lambda *args: "goal",
                                    lambda *args: {"Wait": 0.5, "Go": 0.5}, warmup=warmup)
            self.addCleanup(runtime.close)
            runtime.start(["seat"])
            runtime.origin = 0
            with patch("time.monotonic", monotonic), patch("time.sleep", sleep):
                turn = runtime.act(dict(role="seat", view={"elapsed": elapsed}, actions=["Go", "Wait"], budget=0.5), [])
            return turn

        long_calls = []
        long_turn = run(2.0, lambda: long_calls.append("warm"))
        self.assertEqual(["warm"], long_calls)
        self.assertTrue(long_turn["prewarmed"])
        self.assertFalse(long_turn["missedDeadline"])

        short_calls = []
        short_turn = run(0.8, lambda: short_calls.append("warm"))
        self.assertEqual([], short_calls)
        self.assertFalse(short_turn["prewarmed"])
        self.assertFalse(short_turn["missedDeadline"])

    def test_realtime_late_prewarm_causes_late_start_wait(self):
        now = [0.0]
        calls = []
        scored = []

        def monotonic():
            return now[0]

        def sleep(seconds):
            now[0] += seconds

        def warmup():
            calls.append("warm")
            now[0] += 1.0

        def classify(rules, strategy, request):
            scored.append(request)
            return {"Wait": 0.5, "Go": 0.5}

        runtime = ChoiceRuntime(0, "rules", True, lambda *args: "goal", classify, warmup=warmup)
        self.addCleanup(runtime.close)
        runtime.start(["seat"])
        runtime.origin = 0
        with patch("time.monotonic", monotonic), patch("time.sleep", sleep):
            turn = runtime.act(dict(role="seat", view={"elapsed": 2.0}, actions=["Go", "Wait"], budget=0.2), [])
        self.assertEqual(["warm"], calls)
        self.assertEqual([], scored)
        self.assertTrue(turn["prewarmed"])
        self.assertEqual("Wait", turn["action"])
        self.assertTrue(turn["missedDeadline"])
        self.assertEqual("lateStart", turn["deadlineCause"])

    def test_realtime_expired_queued_scorer_is_not_executed(self):
        entered, release, finished = Event(), Event(), Event()
        calls = []

        def classify(rules, strategy, request):
            marker = request["view"]["marker"]
            calls.append(marker)
            if marker == "first":
                entered.set()
                release.wait(2)
                finished.set()
            return {"Wait": 0.5, "Go": 0.5}

        runtime = ChoiceRuntime(0, "rules", True, lambda *args: "goal", classify)
        self.addCleanup(runtime.close)
        runtime.start(["seat"])
        base = dict(role="seat", actions=["Go", "Wait"])
        first = runtime.act(dict(base, view={"elapsed": 0, "marker": "first"}, budget=0.12), [])
        self.assertTrue(entered.is_set())
        self.assertTrue(first["missedDeadline"])
        second = runtime.act(dict(base, view={"elapsed": 0.12, "marker": "second"}, budget=0.03), [])
        self.assertTrue(second["missedDeadline"])
        release.set()
        self.assertTrue(finished.wait(1))
        third = runtime.act(dict(base, view={"elapsed": 0.15, "marker": "third"}, budget=0.5), [])
        self.assertFalse(third["missedDeadline"])
        self.assertEqual(["first", "third"], calls)

    def test_split_decisions_route_strategic_events_to_upper(self):
        calls = []

        def reflex(rules, strategy, request):
            calls.append(("reflex", request["event"]))
            return {"Wait": 1.0, "Go": 0.0}

        def upper(rules, strategy, request):
            calls.append(("upper", request["event"]))
            return {"Wait": 0.0, "Go": 1.0}

        runtime = ChoiceRuntime(0, "rules", False, lambda *args: "goal", reflex,
                                strategic=["think"], upper=upper)
        self.addCleanup(runtime.close)
        runtime.start(["seat"])
        base = dict(role="seat", view={"elapsed": 1}, actions=["Go", "Wait"])
        strategic = runtime.act(dict(base, event="think"), [])
        reflex_turn = runtime.act(dict(base, event="react"), [])
        self.assertEqual([("upper", "think"), ("reflex", "react")], calls)
        self.assertEqual("Go", strategic["action"])
        self.assertEqual("strategic", strategic["decisionTier"])
        self.assertEqual("Wait", reflex_turn["action"])
        self.assertEqual("reflex", reflex_turn["decisionTier"])
        with self.assertRaisesRegex(ValueError, "upper scorer"):
            ChoiceRuntime(0, "rules", False, lambda *args: "goal", reflex, strategic=["think"])

    def test_intent_memory_routes_only_routed_events_with_role_intent(self):
        upper_calls = []
        scored = []

        def plan(role, request, recent):
            return dict(objective=f"{role} objective", priorities="steady", intent=f"{role} intent")

        def lower(rules, strategy, request):
            scored.append((request["role"], request["event"], dict(strategy)))
            return {"Wait": 0.5, "Go": 0.5}

        def upper(rules, strategy, request):
            upper_calls.append(request["event"])
            return {"Wait": 0.5, "Go": 0.5}

        runtime = ChoiceRuntime(0, "rules", False, plan, lower, upper=upper, intent_events=["think"])
        self.addCleanup(runtime.close)
        runtime.start(["Front", "Rear"])
        turns = {}
        for role in ("Front", "Rear"):
            base = dict(role=role, view={"elapsed": 1}, actions=["Go", "Wait"])
            turns[(role, "think")] = runtime.act(dict(base, event="think"), [])
            turns[(role, "react")] = runtime.act(dict(base, event="react"), [])

        self.assertEqual([("Front", "think"), ("Front", "react"), ("Rear", "think"), ("Rear", "react")],
                         [(role, event) for role, event, _ in scored])
        by_call = {(role, event): strategy for role, event, strategy in scored}
        for role in ("Front", "Rear"):
            self.assertEqual(f"{role} intent", by_call[(role, "think")]["intent"])
            self.assertEqual(f"{role} objective", by_call[(role, "react")]["objective"])
            self.assertNotIn("intent", by_call[(role, "react")])
            self.assertEqual("intent", turns[(role, "think")]["decisionTier"])
            self.assertEqual("reflex", turns[(role, "react")]["decisionTier"])
            self.assertIn("intent", runtime.plans[role])
        self.assertEqual([], upper_calls)
        with self.assertRaisesRegex(ValueError, "overlap"):
            ChoiceRuntime(0, "rules", False, plan, lower, strategic=["think"], upper=upper, intent_events=["think"])

    def test_intent_memory_discards_stale_update_and_applies_matching_epoch(self):
        entered, release = Event(), Event()
        upper_calls = []
        scored = []
        updates = []

        def strategy(label):
            return dict(objective=label, priorities="steady", intent=label + " intent")

        def plan(role, request, recent):
            if request is None:
                return strategy("initial")
            updates.append(request.get("epoch"))
            if len(updates) == 1:
                entered.set()
                release.wait(2)
                return strategy("stale")
            return strategy("updated")

        def lower(rules, strategy, request):
            scored.append((request["event"], dict(strategy)))
            return {"Wait": 0.5, "Go": 0.5}

        def upper(rules, strategy, request):
            upper_calls.append(request["event"])
            return {"Wait": 0.5, "Go": 0.5}

        runtime = ChoiceRuntime(0, "rules", True, plan, lower, upper=upper, intent_events=["think"])
        runtime.start(["Front"])
        base = dict(role="Front", event="think", actions=["Go", "Wait"], budget=5)
        try:
            runtime.act(dict(base, view={"elapsed": 0}, epoch=1, replan=True), [])
            self.assertTrue(entered.wait(1))
            future = runtime.updates["Front"][1]
            release.set()
            self.assertEqual("stale", future.result(timeout=1)["objective"])

            scored.clear()
            stale = runtime.act(dict(base, view={"elapsed": 0.01}, epoch=2, replan=False), [])
            self.assertNotIn("Front", runtime.updates)
            self.assertEqual("initial intent", scored[-1][1]["intent"])
            self.assertEqual("initial", stale["strategy"]["objective"])

            runtime.act(dict(base, view={"elapsed": 0.02}, epoch=2, replan=True), [])
            self.assertEqual("updated", runtime.updates["Front"][1].result(timeout=1)["objective"])
            scored.clear()
            applied = runtime.act(dict(base, view={"elapsed": 0.03}, epoch=2, replan=False), [])
            self.assertEqual("updated intent", scored[-1][1]["intent"])
            self.assertEqual("updated", applied["strategy"]["objective"])
            self.assertEqual("intent", applied["decisionTier"])
            self.assertEqual([1, 2], updates)
            self.assertEqual([], upper_calls)
        finally:
            release.set()
            runtime.close()

    def test_split_decisions_upper_timeout_does_not_block_reflex(self):
        entered, release = Event(), Event()
        calls = []

        def upper(rules, strategy, request):
            entered.set()
            release.wait(2)
            return {"Wait": 0.0, "Go": 1.0}

        def reflex(rules, strategy, request):
            calls.append(request["event"])
            return {"Wait": 0.0, "Go": 1.0}

        runtime = ChoiceRuntime(0, "rules", True, lambda *args: "goal", reflex,
                                strategic=["think"], upper=upper)
        runtime.start(["seat"])
        base = dict(role="seat", actions=["Go", "Wait"])
        try:
            first = runtime.act(dict(base, event="think", view={"elapsed": 0}, budget=0.25), [])
            self.assertTrue(entered.is_set())
            self.assertEqual("strategic", first["decisionTier"])
            self.assertTrue(first["missedDeadline"])
            self.assertEqual("scoring", first["deadlineCause"])
            second = runtime.act(dict(base, event="react", view={"elapsed": 0.27}, budget=0.5), [])
            self.assertEqual("reflex", second["decisionTier"])
            self.assertFalse(second["missedDeadline"])
            self.assertEqual("Go", second["action"])
            self.assertEqual(["react"], calls)
        finally:
            release.set()
            runtime.close()

    def test_cli_rejects_multiple_choice_models(self):
        script = Path(__file__).with_name("playtest.py")
        result = subprocess.run(
            [sys.executable, str(script), "agent", "tandem-rails", "x", "--nanojev", "a", "--openjev", "b"],
            capture_output=True, text=True)
        self.assertEqual(2, result.returncode)
        self.assertIn("not allowed with argument", result.stderr)

    def test_cli_rejects_decider_with_choice_port_and_direct(self):
        script = Path(__file__).with_name("playtest.py")
        cases = [
            ["--decision", "direct", "--decider", "bundle"],
            ["--decision", "choice", "--choice-port", "18087", "--decider", "bundle"],
        ]
        for extra in cases:
            with self.subTest(extra=extra):
                result = subprocess.run(
                    [sys.executable, str(script), "agent", "tandem-rails", "x", *extra],
                    capture_output=True, text=True)
                self.assertEqual(2, result.returncode)
                self.assertIn("--nanojev/--openjev/--decider requires a hierarchical agent, without --choice-port",
                              result.stderr)

    def test_cli_rejects_invalid_intent_memory_combinations(self):
        script = Path(__file__).with_name("playtest.py")
        cases = [
            ["--preset", "local-hierarchical", "--intent-memory", "--split-decisions"],
            ["--preset", "worker-hierarchical", "--intent-memory"],
            ["--brain", "local", "--decision", "choice", "--clock", "paused", "--intent-memory"],
            ["--preset", "local-hierarchical", "--encoding", "semantic", "--intent-memory"],
        ]
        for extra in cases:
            with self.subTest(extra=extra):
                result = subprocess.run(
                    [sys.executable, str(script), "agent", "tandem-rails", "x", "--variant", "Hybrid", "--trial", "10", *extra],
                    capture_output=True, text=True)
                self.assertEqual(2, result.returncode)
                self.assertIn("--intent-memory requires a realtime local hierarchical raw data decider", result.stderr)

    def test_cli_accepts_intent_memory_local_hierarchical(self):
        argv = ["agent", "tandem-rails", "cli-intent-memory", "--preset", "local-hierarchical",
                "--variant", "Hybrid", "--trial", "10", "--intent-memory"]
        with patch.object(sys, "argv", ["playtest.py", *argv]), patch.object(playtest, "run_agent") as agent, patch.object(Path, "mkdir"):
            playtest.main()
        agent.assert_called_once()
        args = agent.call_args.args[0]
        self.assertTrue(args.intent_memory)
        self.assertFalse(args.split_decisions)
        self.assertEqual(Path("build/deciders/d3-lite"), args.decider)
        self.assertEqual("realtime", args.clock)
        self.assertEqual("data", args.observation)

    def test_hierarchical_choice_defaults_to_d3_lite_decider(self):
        default = Path("build/deciders/d3-lite")
        alternate = Path("build/deciders/d3-nano")
        cases = [
            ("local", ["agent", "tandem-rails", "cli-default-local", "--preset", "local-hierarchical",
                       "--variant", "Hybrid", "--trial", "10"], default),
            ("worker", ["agent", "tandem-rails", "cli-default-worker", "--preset", "worker-hierarchical",
                        "--variant", "Hybrid", "--trial", "10"], default),
            ("flow-local", ["flow", "tandem-rails", "cli-default-flow-local", "--flow", "local"], default),
            ("flow-partner", ["flow", "tandem-rails", "cli-default-flow-partner", "--flow", "partner"], default),
            ("direct", ["agent", "tandem-rails", "cli-default-direct", "--variant", "Hybrid", "--trial", "10"], None),
            ("choice-port", ["agent", "tandem-rails", "cli-default-choice-port", "--preset", "local-hierarchical",
                             "--variant", "Hybrid", "--trial", "10", "--choice-port", "18087"], None),
            ("alternate", ["agent", "tandem-rails", "cli-default-alternate", "--preset", "local-hierarchical",
                           "--variant", "Hybrid", "--trial", "10", "--decider", str(alternate)], alternate),
        ]
        for name, argv, expected in cases:
            with self.subTest(name=name):
                with patch.object(sys, "argv", ["playtest.py", *argv]), patch.object(playtest, "run_agent") as agent, patch.object(Path, "mkdir"):
                    playtest.main()
                agent.assert_called_once()
                args = agent.call_args.args[0]
                self.assertEqual(args.decider, expected)

    def test_studio_single_player_adapter_drives_bridge(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "studio_agent.py").write_text("""
from play_studio_agent import RoundDriver

def add_arguments(parser):
    pass

def prepare_trial(args, folder, trial, read):
    pass

class Driver(RoundDriver):
    roles = ('Pilot',)
    rules = {'Pilot': 'Launch the rocket'}
    state_key = 'rocket'
    timeout = 2

    async def start_round(self, observed):
        _, elapsed, received = observed['Pilot']
        self.sync_clock(elapsed, received)

    def step(self, observed):
        state, elapsed, _ = observed['Pilot']
        if state['airborne']:
            return {'clear': True}
        if not self.tasks:
            self.submit_event('Pilot', {'view': {'elapsed': elapsed}}, 'Ignite')

    def input_chain(self, request, action, context):
        return [(0, context)] if action == 'Launch' else []
""", encoding="utf-8")
            adapter = play_studio_agent.load_adapter(folder)
            with self.assertRaises(ValueError):
                play_studio_agent.StudioExchange(["one", "two"], adapter, {})
            studio = play_studio_agent.StudioExchange(["one"], adapter, {})
            inputs = []

            async def call(tool, *, studio_id, datamodel_type, code):
                self.assertEqual(("execute_luau", "one", "Client"), (tool, studio_id, datamodel_type))
                if code == play_studio_agent.OBSERVE_CODE:
                    return json.dumps({"states": {"rocket": {"elapsed": 0, "airborne": bool(inputs)}}})
                inputs.append(code)
                return True

            @asynccontextmanager
            async def connect():
                yield call

            with patch.object(play_studio_agent, "connect", connect):
                result = studio(None, {}, lambda request: "Launch")
            self.assertTrue(result["clear"])
            self.assertEqual([play_studio_agent.dispatch_code("Ignite")], inputs)
            self.assertEqual(["Launch", "Ignite"], [e["value"] for e in result["events"]])

    def test_studio_agent_cli_adds_cat_and_selects_opponent(self):
        argv = ["studio-agent", "tandem-rails", "cli-studio-agent", "--preset", "local-hierarchical",
                "--variant", "Hybrid", "--trial", "10", "--opponent", "Attacker",
                "--clients", "front", "rear", "cat", "spectator"]
        with patch.object(sys, 'argv', ['playtest.py', *argv]), patch.object(playtest, 'run_agent') as agent, patch.object(Path, 'mkdir'):
            playtest.main()
        studio = agent.call_args.args[4]
        self.assertEqual(argv[-4:], studio.clients)
        self.assertEqual('Attacker', agent.call_args.args[2]['opponent'])
        agent.assert_called_once()
        trial = agent.call_args.args[2]
        self.assertEqual("cat-regular", trial["team"]["Cat"])
        self.assertIn("Cat", trial["players"])
        self.assertTrue(trial["id"].endswith("-cat-cat-regular"))

    def test_studio_reset_lobby_returns_terminal_state_to_choosing(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        driver = object.__new__(tandem.Driver)
        actions = []
        observations = []

        async def dispatch(role, action):
            actions.append((role, action))
            return True

        async def observe_roles():
            return observations.pop(0) if observations else {"Front": ({"status": "Choosing"}, 0, 0)}

        driver.dispatch = dispatch
        driver.observe_roles = observe_roles

        async def run():
            observed = await tandem.Driver.reset_lobby(driver, {"Front": ({"status": "Failed"}, 0, 0)})
            self.assertEqual("Choosing", observed["Front"][0]["status"])

        asyncio.run(run())
        self.assertEqual([("Front", "JoinRider"), ("Front", "ModeMenu")], actions)

    def test_studio_dispatch_press_releases_stale_button_hold(self):
        code = play_studio_agent.dispatch_code("Jump")
        release_first = code.index("b:Invoke('dispatch',\"Jump\",false)")
        press = code.index("b:Invoke('dispatch',\"Jump\",true)")
        release_last = code.rindex("b:Invoke('dispatch',\"Jump\",false)")
        self.assertLess(release_first, press)
        self.assertLess(press, release_last)

    def test_studio_input_chain_expands_destinations_and_late_defense(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        driver = object.__new__(tandem.Driver)
        steer = dict(event="steer", budget=0.25, view={})
        self.assertEqual([(0.25, "Right"), (0.4, "Right")], driver.input_chain(steer, "GoRight", -1))
        self.assertEqual([], driver.input_chain(steer, "GoCenter", 0))
        defend = dict(event="defend", budget=0.2, view={"secondsLeft": 1.8})
        self.assertEqual([(1.4, "Jump")], driver.input_chain(defend, "JumpLate", 0))
        self.assertEqual([(0.2, "Guard")], driver.input_chain(defend, "Guard", 0))

    def test_studio_cat_uses_client_choices(self):
        tandem = play_studio_agent.load_adapter(Path('games/tandem-rails/playtest'))
        tracker = tandem.SeatTracker('Cat')
        state = dict(status='Running', catActions=['CatRight', 'Wait'])
        events = tracker.poll(state, 1, {'Cat': {'reaction': 0.2}}, 0)
        self.assertEqual(state['catActions'], events[0][0]['actions'])

    def test_realtime_pending_strategy_and_stale_update(self):
        entered, release = Event(), Event()

        def plan(role, request, recent):
            if request is None:
                return "initial"
            entered.set()
            release.wait(2)
            return "updated"

        scored = []

        def classify(rules, strategy, request):
            scored.append(strategy)
            return {"Wait": 0.5, "Go": 0.5}

        runtime = ChoiceRuntime(0, "rules", True, plan, classify)
        self.addCleanup(runtime.close)
        runtime.start(["seat"])
        base = dict(role="seat", view={"elapsed": 0}, actions=["Go", "Wait"], budget=5, epoch=1, replan=True)
        runtime.act(dict(base), [])
        self.assertTrue(entered.wait(1))
        second = runtime.act(dict(base, view={"elapsed": 0.1}, replan=False), [])
        self.assertEqual(1, second["pendingStrategies"])
        self.assertEqual("initial", second["strategy"])
        future = runtime.updates["seat"][1]
        release.set()
        self.assertEqual("updated", future.result(timeout=2))
        stale = runtime.act(dict(base, view={"elapsed": 0.2}, replan=False, epoch=2), [])
        self.assertEqual(0, stale["pendingStrategies"])
        self.assertEqual("initial", stale["strategy"])
        self.assertEqual("initial", runtime.plans["seat"])
        self.assertEqual(["initial", "initial", "initial"], scored)

    @staticmethod
    def write_seat(run: Path, trial, role: str, client: str, score: int = 100):
        seat = {
            "trial": trial,
            "client": client,
            "player": "Player1" if role == "A" else "Player2",
            "result": {
                "solo": False,
                "role": role,
                "status": "Failed",
                "elapsed": 12.0,
                "score": score,
                "lives": 0,
            },
            "events": [{"kind": "damage", "value": 1, "at": 1.0}],
        }
        (run / f"{role}.json").write_text(json.dumps(seat), encoding="utf-8")


if __name__ == "__main__":
    unittest.main()
