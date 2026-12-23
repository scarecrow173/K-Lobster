import io
import json
import os
import tempfile
import unittest
from contextlib import ExitStack, nullcontext, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import copy

import play_agent
import play_choice
import play_experience
import play_failure_probe
from play_session import SessionConfig


SCENARIOS = {
    "profiles": {
        "front": {"reading": "read", "attentionLoss": 0.0, "motorLoss": 0.0},
        "rear": {"reading": "skip", "attentionLoss": 0.0, "motorLoss": 0.0},
    },
    "scenarios": {
        "mixed": {"manual": "L4", "seed": 7, "overrides": {}},
        "guided": {"manual": "L4", "seed": 7, "overrides": {"Rear": {"reading": "read"}}},
        "clumsy": {"manual": "L4", "seed": 7,
                   "overrides": {"Front": {"motorLoss": 1.0}, "Rear": {"motorLoss": 1.0}}},
        "blind": {"manual": "L4", "seed": 7,
                  "overrides": {"Front": {"attentionLoss": 1.0}, "Rear": {"attentionLoss": 1.0}}},
    },
}


def fill(schema):
    kind = schema["type"]
    if kind == "object":
        return {key: fill(sub) for key, sub in schema["properties"].items()}
    if kind == "integer":
        return schema["minimum"]
    if kind == "string":
        return schema.get("enum", ["テスト"])[0]
    raise ValueError(kind)


class FakeModel:
    def __init__(self, retry="retry"):
        self.retry = retry
        self.calls = []
        self.revisions = 0

    def describe(self):
        return {"weights": "fake", "build": "test"}

    def ask(self, prompt, data, schema, limit, temperature=0):
        self.calls.append(dict(prompt=prompt, data=data, schema=schema, limit=limit))
        keys = set(schema["properties"])
        if keys == set(play_experience.STATE_FIELDS):
            self.revisions += 1
            return {key: f"{key}-{self.revisions}" for key in play_experience.STATE_FIELDS}
        if keys == {"choice", "reason"}:
            return {"choice": self.retry, "reason": "自分の記憶にもう一度試す理由がある"}
        return fill(schema)


def player(role):
    return dict(role=role, persona=f"{role}-persona", style="careful", motive="finish",
                reaction=0, mode="Hybrid")


def request(role, event="track", lives=5, ping=None, at=1.0):
    view = {"elapsed": at, "lives": lives, "score": 0}
    if ping:
        view["ping"] = ping
    return dict(role=role, event=event, question="question", view=view, actions=["Wait"], budget=0.5)


class ExperienceTest(unittest.TestCase):
    def test_failed_round_probe_keeps_outcome_out_of_fresh_condition(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            trial = dict(team={"Front":"p"}, players={"Front":dict(motive="finish", style="safe", reaction=0.2)},
                         variant="Hybrid", offset=0)
            play_agent.write(root / "identity.json", dict(identity=dict(trial=trial)))
            play_agent.write(root / "metrics.json", dict(clear=False, lives=0, elapsed=9))
            row = dict(role="Front", event="track", action="Wait", actions=["Wait","PingLeft"], view=dict(elapsed=1, lives=2))
            path = root / "Front.jsonl"
            path.write_text(json.dumps(row))
            model = SimpleNamespace(ask=lambda *a: dict(intent="finish", choice="retry", turn=1, priority="coordinate earlier"))
            fresh, retry = play_failure_probe.pairs(root, "Front", model, "")
            self.assertEqual("", fresh[2]["reflection"])
            self.assertIn("track: Wait. Lives 2 to 0. Cause uncertain. Next priority to test: coordinate earlier.", retry[2]["reflection"])
            self.assertEqual([], fresh[2]["episodes"])
            self.assertEqual(["track", "outcome"], [e["event"] for e in retry[2]["episodes"]])
            path.write_text(json.dumps(dict(row, role="Rear")))
            with self.assertRaises(ValueError):
                list(play_failure_probe.pairs(root, "Front", model, ""))

    def test_terminal_loss_uses_only_own_current_round_loss_intervals(self):
        model = FakeModel()
        memory = play_experience.SeatExperience(model, "", player("Front"))
        memory.episodes = [{"event": "outcome"}]
        for at, lives in [(1, 2), (2, 2), (3, 1)]:
            memory.record(dict(role="Front", event="track", action="Wait", missedDeadline=at == 2,
                               view=dict(elapsed=at, lives=lives)))
        memory.finish(dict(clear=False, lives=0))
        losses = model.calls[0]["data"]["losses"]
        self.assertEqual([2, 3], [row["turn"]["at"] for row in losses])
        self.assertIn("deadline missed", model.calls[1]["data"]["memory"]["reflection"])
        memory.finish(dict(clear=True, lives=1))
        self.assertEqual(3, len(model.calls))

    def test_gate_requires_opt_in_data_decisions_and_no_resume_layers(self):
        args = self.agent_args()
        with patch.dict(os.environ, {"KL_EXPERIENCE": "0"}):
            self.assertFalse(play_agent.experience_enabled(args))
        with patch.dict(os.environ, {"KL_EXPERIENCE": "1"}):
            self.assertTrue(play_agent.experience_enabled(args))
            for accepted in (dict(preset="local-hierarchical", decision="choice", clock="realtime"),
                             dict(preset="worker-direct", brain="worker"),
                             dict(preset="worker-hierarchical", brain="worker", decision="choice", clock="realtime"),
                             dict(preset=None, decision="choice"),
                             dict(preset=None, decision="choice", clock="realtime")):
                with self.subTest(accepted=accepted):
                    self.assertTrue(play_agent.experience_enabled(self.agent_args(**accepted)))
            rejected = [
                dict(preset=None, clock="realtime"),
                dict(preset=None, decision="choice", clock="fixed"),
                dict(preset=None, observation="image"),
                dict(baseline="base"),
                dict(resume_from="old"),
                dict(defer_assessment=True),
            ]
            for changes in rejected:
                with self.subTest(changes=changes):
                    bad = self.agent_args(**changes)
                    with self.assertRaises(ValueError):
                        play_agent.experience_enabled(bad)

    def test_session_config_normalizes_experience_modes_for_agent_seats(self):
        base = {
            "runtime": "lune", "clock": "paused",
            "seats": {
                "Front": {"controller": "agent"},
                "Rear": {"controller": "agent", "experience": "session"},
                "Cat": {"controller": "cpu"},
            },
            "agent": {"brain": "worker", "decision": "direct", "observation": "data", "experience": "fork"},
        }
        config = SessionConfig.parse(base)
        self.assertEqual("fork", config.experience)
        self.assertEqual({"Front": "fork", "Rear": "session"}, config.seat_experiences)
        self.assertEqual("none", config.seats["Cat"].experience)
        args = SimpleNamespace()
        config.configure(args)
        self.assertEqual("fork", args.experience)
        self.assertEqual({"Front": "fork", "Rear": "session"}, args.seat_experiences)

        for mode in play_experience.EXPERIENCE_MODES:
            for brain in ("local", "worker"):
                with self.subTest(mode=mode, brain=brain):
                    data = copy.deepcopy(base)
                    data["agent"]["experience"] = mode
                    data["agent"]["brain"] = brain
                    self.assertEqual(mode, SessionConfig.parse(data).experience)
        legacy = copy.deepcopy(base)
        legacy["agent"]["experience"] = True
        self.assertEqual("session", SessionConfig.parse(legacy).experience)

    def test_session_config_rejects_invalid_experience_scope(self):
        base = {
            "runtime": "lune", "clock": "paused",
            "seats": {"Front": {"controller": "agent"}, "Cat": {"controller": "cpu"}},
            "agent": {"brain": "local", "decision": "direct", "observation": "data", "experience": "session"},
        }
        for change in (
                lambda data: data["agent"].update(experience="forever"),
                lambda data: data["seats"]["Cat"].update(experience="session"),
                lambda data: data["agent"].update(observation="visual")):
            with self.subTest(change=change):
                data = copy.deepcopy(base)
                change(data)
                with self.assertRaises(ValueError):
                    SessionConfig.parse(data)

    def test_revision_uses_previous_state_and_bounded_own_episodes(self):
        model = FakeModel()
        memory = play_experience.SeatExperience(model, "rules", player("Front"), episode_limit=2)
        first = request("Front", at=1.0)
        memory.prepare(first)
        for index in range(3):
            turn = dict(request("Front", at=index + 1.0), action="PingLeft", intent="左へ")
            memory.record(turn)

        before = len(model.calls)
        revision = memory.prepare(request("Front", event="defend", ping="ジャンプ！", at=4.0))
        self.assertEqual(["ping"], revision["trigger"])
        call = model.calls[-1]
        self.assertGreater(len(model.calls), before)
        self.assertEqual("belief-1", call["data"]["previous"]["belief"])
        self.assertEqual(2, len(call["data"]["episodes"]))
        self.assertEqual([2.0, 3.0], [item["at"] for item in call["data"]["episodes"]])
        self.assertEqual("ジャンプ！", call["data"]["current"]["view"]["ping"])
        self.assertEqual("belief-2", memory.snapshot()["belief"])

    def test_memory_isolation_and_loss_reflection(self):
        model = FakeModel()
        front = play_experience.SeatExperience(model, "rules", player("Front"))
        rear = play_experience.SeatExperience(model, "rules", player("Rear"))
        front.prepare(request("Front", at=1.0))
        front.record(dict(request("Front", at=1.0), action="PingLeft", intent="左へ"))
        rear.prepare(request("Rear", event="steer", ping="← 左", at=1.1))
        rear.record(dict(request("Rear", event="steer", ping="← 左", at=1.1), action="GoLeft", intent="左へ"))

        revision = front.prepare(request("Front", event="defend", lives=4, ping="ジャンプ！", at=2.0))
        self.assertEqual(["loss", "ping"], revision["trigger"])
        call = model.calls[-1]
        self.assertEqual({"before": 5, "after": 4}, call["data"]["lifeChange"])
        self.assertIn("life was just lost", call["prompt"])
        self.assertTrue(all(item["role"] == "Front" for item in call["data"]["episodes"]))
        self.assertNotIn("GoLeft", json.dumps(call["data"], ensure_ascii=False))
        self.assertEqual("reflection-3", front.snapshot()["reflection"])
        foreign = dict(front.snapshot(), episodes=[dict(role="Rear", event="steer")])
        with self.assertRaisesRegex(ValueError, "another seat"):
            play_experience.SeatExperience(model, "rules", player("Front"), foreign)

    def test_decide_receives_and_logs_experience_snapshot(self):
        model = FakeModel()
        memory = dict(belief="b", knowledge="k", emotion="e", partnerTrust="t", reflection="r", episodes=[])
        trial = dict(id="t", offset=0, variant="Hybrid", team={"Front": "front"},
                     players={"Front": dict(style="careful", motive="finish", reaction=0)})
        turn = play_agent.decide(model, "rules", trial, request("Front"), [], experience=memory)
        decide_call = model.calls[-1]
        self.assertEqual(memory, decide_call["data"]["experience"])
        self.assertEqual(memory, turn["experience"])
        self.assertEqual("Wait", turn["action"])

    def test_retry_carries_state_into_one_extra_fresh_round_then_stops(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(temp, retry="retry")
            trial_id = "trial"
            first_root = out / "agent" / trial_id
            second_root = out / "experience" / "round-2" / "agent" / trial_id
            self.assertEqual(2, len(exchanges))
            first = json.loads((first_root / "experience.json").read_text(encoding="utf-8"))
            second = json.loads((second_root / "experience.json").read_text(encoding="utf-8"))
            self.assertTrue(first["retry"])
            self.assertFalse(first["capped"])
            self.assertEqual("experience/round-2", first["nextRound"])
            self.assertTrue(second["retry"])
            self.assertTrue(second["capped"])
            self.assertNotIn("nextRound", second)
            self.assertFalse((out / "experience" / "round-3").exists())
            logged_turn = json.loads((first_root / "Front.jsonl").read_text(encoding="utf-8").splitlines()[0])
            self.assertIn("belief", logged_turn["experience"])
            self.assertTrue((first_root / "Front.experience.jsonl").exists())
            seed = json.loads((second_root / "experience.seed.json").read_text(encoding="utf-8"))
            self.assertEqual("outcome", seed["Front"]["episodes"][-1]["event"])
            identity = json.loads((second_root / "identity.json").read_text(encoding="utf-8"))
            self.assertEqual(2, identity["identity"]["experience"]["round"])
            self.assertTrue(identity["identity"]["experience"]["carried"])
            self.assertGreater(model.revisions, 0)

    def test_leave_stops_without_extra_round(self):
        with tempfile.TemporaryDirectory() as temp:
            out, _, exchanges = self.run_fake_session(temp, retry="leave")
            self.assertEqual(1, len(exchanges))
            record = json.loads((out / "agent" / "trial" / "experience.json").read_text(encoding="utf-8"))
            self.assertFalse(record["retry"])
            self.assertFalse((out / "experience" / "round-2").exists())

    def test_session_experience_stays_inside_one_run(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(temp, retry="retry", experience_mode="session")
            self.assertEqual(2, len(exchanges))
            root = out / "agent" / "trial"
            record = json.loads((root / "experience.json").read_text(encoding="utf-8"))
            self.assertTrue(record["retry"])
            self.assertEqual("session", record["continuation"])
            self.assertEqual({"Front": "session", "Rear": "session"}, record["modes"])
            self.assertIn("carried", record)
            self.assertFalse((out.parent / "profiles").exists())
            logged_turn = json.loads((root / "Front.jsonl").read_text(encoding="utf-8").splitlines()[0])
            self.assertIn("belief", logged_turn["experience"])
            self.assertGreater(model.revisions, 0)

    def test_none_experience_leaves_agent_turns_stateless(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(temp, retry="retry", experience_mode="none")
            self.assertEqual(1, len(exchanges))
            root = out / "agent" / "trial"
            self.assertFalse((root / "experience.json").exists())
            logged_turn = json.loads((root / "Front.jsonl").read_text(encoding="utf-8").splitlines()[0])
            self.assertNotIn("experience", logged_turn)
            self.assertEqual(0, model.revisions)

    def test_fork_restores_profile_without_modifying_source(self):
        with tempfile.TemporaryDirectory() as temp:
            self.run_fake_session(temp, retry="leave", experience_mode="persistent")
            profile = Path(temp) / "profiles/front/Front.json"
            original = profile.read_bytes()
            out, _, exchanges = self.run_fake_session(temp, retry="leave", experience_mode="fork", run="branch")
            self.assertEqual(1, len(exchanges))
            root = out / "agent/trial"
            seed = json.loads((root / "experience.seed.json").read_bytes())
            self.assertEqual(json.loads(original)["memory"], seed["Front"])
            self.assertEqual(original, profile.read_bytes())
            self.assertNotEqual(original, (root / "Front.profile.json").read_bytes())

    def test_seat_overrides_can_exclude_one_agent(self):
        with tempfile.TemporaryDirectory() as temp:
            out, _, _ = self.run_fake_session(
                temp, retry="retry", experience_mode="none", seat_experiences={"Front": "session"})
            root = out / "agent" / "trial"
            record = json.loads((root / "experience.json").read_text(encoding="utf-8"))
            self.assertEqual({"Front": "session", "Rear": "none"}, record["modes"])
            self.assertEqual(["Front"], list(record["memories"]))
            front = json.loads((root / "Front.jsonl").read_text(encoding="utf-8").splitlines()[0])
            rear = json.loads((root / "Rear.jsonl").read_text(encoding="utf-8").splitlines()[0])
            self.assertIn("experience", front)
            self.assertNotIn("experience", rear)
            self.assertFalse((root / "Rear.experience.jsonl").exists())

    def test_play_session_config_drives_worker_experience(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(
                temp, retry="leave", brain="worker", session_experience="session")
            self.assertEqual(1, len(exchanges))
            root = out / "agent" / "trial"
            session = json.loads((root / "session.json").read_text(encoding="utf-8"))
            self.assertEqual("session", session["experience"])
            self.assertEqual({"Front": "session", "Rear": "session"},
                             {role: seat["experience"] for role, seat in session["seats"].items()})
            logged_turn = json.loads((root / "Front.jsonl").read_text(encoding="utf-8").splitlines()[0])
            self.assertIn("belief", logged_turn["experience"])
            self.assertGreater(model.revisions, 0)

    def test_play_session_config_drives_worker_hierarchical_experience(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(
                temp, retry="leave", decision="choice", brain="worker", session_experience="session")
            self.assertEqual(1, len(exchanges))
            plan_calls = [call for call in model.calls
                          if set(call["schema"]["properties"]) == {"objective", "priorities"}]
            self.assertTrue(plan_calls)
            self.assertTrue(all("experience" in call["data"] for call in plan_calls))
            self.assertGreater(model.revisions, 0)

    @staticmethod
    def agent_args(**changes):
        values = dict(port=1, model="fake", brain="local", decision="direct", clock="paused",
                      observation="data", baseline=None, resume_from=None, defer_assessment=False,
                      decider=None, openjev=None, nanojev=None, choice_port=None,
                      prewarm_decider=False, prewarm_choice=False, encoding="raw",
                      split_decisions=False, intent_memory=False, preset="local-direct", scenario=None)
        values.update(changes)
        return SimpleNamespace(**values)

    def run_fake_session(self, temp, retry, decision="direct", clock="paused", env=None,
                         actions=None, scenario=None, experience_env=True, scenarios_doc=None,
                         brain="local", experience_mode=None, seat_experiences=None, session_experience=None, run="out"):
        root = Path(temp)
        folder = root / "playtest"
        folder.mkdir(exist_ok=True)
        (folder / "agent.txt").write_text("rules", encoding="utf-8")
        (folder / "agent.luau").write_text("-- fake driver", encoding="utf-8")
        (folder / "motives.json").write_text(json.dumps({"front": "finish", "rear": "finish"}), encoding="utf-8")
        (folder / "config.json").write_text(json.dumps({"sources": []}), encoding="utf-8")
        (folder / "manual.json").write_text(json.dumps({
            "objective": "OBJECTIVE-SENTINEL",
            "levels": dict({f"L{i}": f"MANUAL-L{i}-SENTINEL-TEXT" for i in range(5)}, L0=""),
        }), encoding="utf-8")
        (folder / "scenarios.json").write_text(json.dumps(scenarios_doc if scenarios_doc is not None else SCENARIOS),
                                               encoding="utf-8")
        trial = dict(id="trial", offset=0, variant="Hybrid", team={"Front": "front", "Rear": "rear"},
                     players={"Front": dict(style="careful", reaction=0),
                              "Rear": dict(style="careful", reaction=0)})
        out = root / run
        model = FakeModel(retry)
        exchanges = []

        def exchange(script, driver_trial, act):
            exchanges.append(driver_trial["id"])
            events = []
            for role, event, at, ping in (("Front", "track", 1.0, None),
                                          ("Rear", "steer", 1.1, "→ 右")):
                req = request(role, event=event, ping=ping, at=at)
                if actions:
                    req["actions"] = list(actions)
                action = act(req)
                events.append(dict(role=role, at=at, kind="decisionInput", value=action))
            return dict(mode=driver_trial["variant"], clear=False, elapsed=2.0, lives=4,
                        score=20, hits=1, heals=0, events=events)

        def fake_classify(port, rules, strategy, req):
            return {action: 1.0 / len(req["actions"]) for action in req["actions"]}

        changes = dict(decision=decision, clock=clock, scenario=scenario, brain=brain,
                       preset="local-direct" if decision == "direct" else None)
        if experience_mode is not None:
            changes["experience"] = experience_mode
        if seat_experiences is not None:
            changes["seat_experiences"] = seat_experiences
        args = self.agent_args(**changes)
        if session_experience is not None:
            settings = {
                "runtime": "lune", "clock": clock,
                "seats": {"Front": {"controller": "agent"}, "Rear": {"controller": "agent"}},
                "agent": {
                    "brain": brain,
                    "decision": "hierarchical" if decision == "choice" else "direct",
                    "observation": "data", "experience": session_experience,
                },
                "observers": ["assessment"],
            }
            SessionConfig.parse(settings).configure(args)
        environment = {"KL_EXPERIENCE": "1"} if experience_env else {}
        environment.update(env or {})
        mailbox_patch = nullcontext()
        if brain == "worker":
            class FakeMailbox:
                def __init__(self, path):
                    self.path = path
                    path.mkdir(parents=True, exist_ok=True)

                def __enter__(self):
                    return self

                def __exit__(self, exc_type, exc, tb):
                    return None

                def ask(self, system, data, schema, limit, temperature=0, *, cancelled=None):
                    return model.ask(system, data, schema, limit, temperature)

                def close(self, failed=False):
                    return None

            mailbox_patch = patch.object(play_agent.play_worker, "Mailbox", FakeMailbox)
        with patch.dict(os.environ, environment), \
                patch.object(play_agent, "LocalModel", lambda port, name: model), \
                mailbox_patch, \
                patch.object(play_choice, "classify", fake_classify), \
                redirect_stdout(io.StringIO()):
            with ExitStack() as stack:
                play_agent.run_session(args, folder, trial, out, exchange, stack)
        return out, model, exchanges


    def test_paused_choice_revises_and_plans_with_experience_snapshot(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(temp, retry="leave", decision="choice")
            root = out / "agent" / "trial"
            entries = [json.loads(line)
                       for line in (root / "Rear.experience.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(any("ping" in entry["trigger"] for entry in entries))
            plan_calls = [call for call in model.calls
                          if set(call["schema"]["properties"]) == {"objective", "priorities"}]
            self.assertTrue(plan_calls)
            self.assertTrue(all("experience" in call["data"] for call in plan_calls))
            revised = [call["data"]["experience"]["belief"] for call in plan_calls]
            self.assertTrue(any(belief.startswith("belief-") for belief in revised), revised)
            revisions = [call for call in model.calls
                         if set(call["schema"]["properties"]) == set(play_experience.STATE_FIELDS)]
            self.assertTrue(revisions)
            self.assertTrue(all("current" in call["data"] for call in revisions))
            turns = [json.loads(line)
                     for line in (root / "Rear.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(turns)
            self.assertNotIn("appliedExperience", json.dumps(turns, ensure_ascii=False))

    def test_hidden_ping_is_neither_perceived_nor_revised_in_choice(self):
        with tempfile.TemporaryDirectory() as temp:
            env = {"KL_ATTENTION_LOSS": "1"}
            out, model, _ = self.run_fake_session(temp, retry="leave", decision="choice", env=env)
            root = out / "agent" / "trial"
            turns = [json.loads(line)
                     for line in (root / "Rear.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(turns)
            self.assertTrue(all("ping" not in turn["view"] for turn in turns))
            entries = []
            log = root / "Rear.experience.jsonl"
            if log.exists():
                entries = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]
            self.assertFalse(any("ping" in entry["trigger"] for entry in entries))
            ping_revisions = [call for call in model.calls
                              if set(call["schema"]["properties"]) == set(play_experience.STATE_FIELDS)
                              and call["data"]["current"]["view"].get("ping")]
            self.assertEqual([], ping_revisions)

    def test_stale_async_revision_is_rejected_on_epoch_mismatch(self):
        model = FakeModel()
        memory = play_experience.SeatExperience(model, "rules", player("Front"))
        snapshots = {}
        prepare = play_agent.experience_prepare({"Front": memory}, snapshots)

        def plan(role, req, recent):
            return {"objective": "goal", "priorities": "steady"}

        def scorer(rules, strategy, req):
            return {"Wait": 0.5, "Go": 0.5}

        runtime = play_choice.ChoiceRuntime(0, "rules", True, plan, scorer, prepare=prepare)
        self.addCleanup(runtime.close)
        runtime.start(["Front"])
        first = dict(request("Front", event="defend", ping="ジャンプ！", at=0.0), epoch=1, replan=True)
        first["actions"] = ["Go", "Wait"]
        turn = runtime.act(first, [])
        self.assertNotIn("appliedExperience", turn)
        runtime.updates["Front"][1].result(timeout=2)
        self.assertGreater(model.revisions, 0)
        second = dict(request("Front", event="defend", at=0.0), epoch=2)
        second["actions"] = ["Go", "Wait"]
        turn = runtime.act(second, [])
        self.assertNotIn("appliedExperience", turn)
        self.assertEqual("", memory.snapshot()["belief"])
        self.assertEqual(0, memory.revision)
        self.assertEqual({}, runtime.drain())

    def test_skip_reading_hides_manual_text_and_question_from_model_calls(self):
        with tempfile.TemporaryDirectory() as temp:
            env = {"KL_MANUAL": "L4", "KL_READING": "skip"}
            out, model, _ = self.run_fake_session(temp, retry="leave", env=env)
            gameplay = [call for call in model.calls
                        if set(call["schema"]["properties"]) == {"action", "intent"}]
            revisions = [call for call in model.calls
                         if set(call["schema"]["properties"]) == set(play_experience.STATE_FIELDS)]
            self.assertTrue(gameplay)
            self.assertTrue(revisions)
            for call in gameplay + revisions:
                self.assertNotIn("partner's signals", call["prompt"])
                self.assertNotIn("MANUAL-L4-SENTINEL-TEXT", call["prompt"])
                self.assertNotIn("MANUAL-L4-SENTINEL-TEXT", json.dumps(call["data"], ensure_ascii=False))
                self.assertNotIn("question", call["data"]["current"])
            self.assertTrue(all("criteria" not in call["data"]["current"] for call in gameplay))
            identity = json.loads((out / "agent" / "trial" / "identity.json").read_text(encoding="utf-8"))
            exposure = identity["identity"]["exposure"]
            self.assertEqual("L4", exposure["available"])
            self.assertEqual("skip", exposure["reading"])
            self.assertEqual("manual", exposure["source"])
            self.assertNotIn("MANUAL-L4-SENTINEL-TEXT", exposure["presented"])
            self.assertIn("OBJECTIVE-SENTINEL", exposure["presented"])

    def test_read_reading_presents_manual_text_in_model_calls(self):
        with tempfile.TemporaryDirectory() as temp:
            env = {"KL_MANUAL": "L4"}
            out, model, _ = self.run_fake_session(temp, retry="leave", env=env)
            gameplay = [call for call in model.calls
                        if set(call["schema"]["properties"]) == {"action", "intent"}]
            self.assertTrue(gameplay)
            self.assertTrue(any("MANUAL-L4-SENTINEL-TEXT" in call["prompt"] for call in gameplay))
            self.assertTrue(all("question" not in call["data"]["current"] for call in gameplay))
            identity = json.loads((out / "agent" / "trial" / "identity.json").read_text(encoding="utf-8"))
            exposure = identity["identity"]["exposure"]
            self.assertEqual("read", exposure["reading"])
            self.assertIn("MANUAL-L4-SENTINEL-TEXT", exposure["presented"])

    def test_invalid_manual_modes_are_rejected(self):
        for env in ({"KL_MANUAL": "L4", "KL_READING": "fast"},
                    {"KL_MANUAL": "L5"},
                    {"KL_READING": "read"}):
            with self.subTest(env=env), tempfile.TemporaryDirectory() as temp:
                with self.assertRaises(ValueError):
                    self.run_fake_session(temp, retry="leave", env=env)

    def gameplay_calls(self, model):
        return [call for call in model.calls
                if set(call["schema"]["properties"]) == {"action", "intent"}]

    def revision_calls(self, model):
        return [call for call in model.calls
                if set(call["schema"]["properties"]) == set(play_experience.STATE_FIELDS)]

    def test_scenario_mixed_seat_prompts_and_identity(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, _ = self.run_fake_session(temp, retry="leave", scenario="mixed",
                                                  experience_env=False)
            gameplay = self.gameplay_calls(model)
            revisions = self.revision_calls(model)
            self.assertTrue(gameplay)
            self.assertTrue(revisions)
            front = [call for call in gameplay + revisions if call["data"]["player"]["role"] == "Front"]
            rear = [call for call in gameplay + revisions if call["data"]["player"]["role"] == "Rear"]
            self.assertTrue(front)
            self.assertTrue(rear)
            for call in front:
                self.assertIn("MANUAL-L4-SENTINEL-TEXT", call["prompt"])
            for call in rear:
                self.assertNotIn("MANUAL-L4-SENTINEL-TEXT", call["prompt"])
            for call in gameplay + revisions:
                self.assertNotIn("partner's signals", call["prompt"])
                self.assertIn("OBJECTIVE-SENTINEL", call["prompt"])
            for call in gameplay:
                self.assertNotIn("question", call["data"]["current"])
                self.assertNotIn("criteria", call["data"]["current"])
                self.assertNotIn("practice", json.dumps(call["data"], ensure_ascii=False))
            identity = json.loads((out / "agent" / "trial" / "identity.json").read_text(encoding="utf-8"))
            scenario = identity["identity"]["scenario"]
            self.assertEqual("mixed", scenario["name"])
            self.assertEqual("L4", scenario["manual"])
            self.assertEqual(7, scenario["seed"])
            self.assertEqual("read", scenario["seats"]["Front"]["reading"])
            self.assertEqual("skip", scenario["seats"]["Rear"]["reading"])
            self.assertIn("MANUAL-L4-SENTINEL-TEXT", scenario["prior"]["Front"])
            self.assertNotIn("MANUAL-L4-SENTINEL-TEXT", scenario["prior"]["Rear"])
            self.assertIn("OBJECTIVE-SENTINEL", scenario["prior"]["Rear"])
            self.assertIn("synthetic", scenario["practiceModel"])
            self.assertNotIn("exposure", identity["identity"])
            self.assertTrue(identity["identity"]["experience"]["enabled"])

    def test_scenario_override_reading_applies_per_role(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, _ = self.run_fake_session(temp, retry="leave", scenario="guided",
                                                  experience_env=False)
            gameplay = self.gameplay_calls(model)
            rear = [call for call in gameplay if call["data"]["player"]["role"] == "Rear"]
            self.assertTrue(rear)
            self.assertTrue(any("MANUAL-L4-SENTINEL-TEXT" in call["prompt"] for call in rear))

    def test_scenario_motor_miss_forces_wait_preserving_intended_action(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, _ = self.run_fake_session(temp, retry="leave", scenario="clumsy",
                                                  actions=["Go", "Wait"], experience_env=False)
            turns = [json.loads(line)
                     for line in (out / "agent" / "trial" / "Front.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(turns)
            for turn in turns:
                self.assertEqual("Wait", turn["action"])
                self.assertEqual("Go", turn["intendedAction"])
                self.assertTrue(turn["motorMiss"])
                self.assertIsNone(turn["infrastructureDeadlineMiss"])
                self.assertEqual(0.5, turn["simulatedReactionSeconds"])
                self.assertEqual(0, turn["priorExecutions"])
                self.assertEqual(1.0, turn["effectiveMotorLoss"])
            gameplay = self.gameplay_calls(model)
            self.assertTrue(all(call["data"]["current"]["actions"] == ["Go", "Wait"] for call in gameplay))

    def test_scenario_attention_miss_removes_ping(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, _ = self.run_fake_session(temp, retry="leave", scenario="blind",
                                                  experience_env=False)
            root = out / "agent" / "trial"
            rear = [json.loads(line)
                    for line in (root / "Rear.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(rear)
            self.assertTrue(all("ping" not in turn["view"] for turn in rear))
            self.assertTrue(all(turn["attentionMiss"] for turn in rear))
            front = [json.loads(line)
                     for line in (root / "Front.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(all(turn["attentionMiss"] is False for turn in front))
            revisions = self.revision_calls(model)
            self.assertTrue(all(not call["data"]["current"]["view"].get("ping") for call in revisions))

    def test_scenario_practice_counts_carry_into_retry_round(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(temp, retry="retry", scenario="mixed",
                                                          actions=["Go", "Wait"], experience_env=False)
            self.assertEqual(2, len(exchanges))
            first = [json.loads(line)
                     for line in (out / "agent" / "trial" / "Front.jsonl").read_text(encoding="utf-8").splitlines()]
            second_root = out / "experience" / "round-2" / "agent" / "trial"
            second = [json.loads(line)
                      for line in (second_root / "Front.jsonl").read_text(encoding="utf-8").splitlines()]
            self.assertTrue(first)
            self.assertTrue(second)
            self.assertEqual("Go", first[0]["action"])
            self.assertEqual(0, first[0]["priorExecutions"])
            self.assertFalse(first[0]["motorMiss"])
            self.assertEqual(1, second[0]["priorExecutions"])
            self.assertEqual(0.0, second[0]["effectiveMotorLoss"])

    def test_invalid_scenario_configs_are_rejected(self):
        bad_seed = dict(SCENARIOS, scenarios={"mixed": {"manual": "L4", "seed": 1.5, "overrides": {}}})
        bad_bool_seed = dict(SCENARIOS, scenarios={"mixed": {"manual": "L4", "seed": True, "overrides": {}}})
        bad_role = dict(SCENARIOS, scenarios={"mixed": {"manual": "L4", "seed": 7,
                                                        "overrides": {"Side": {"reading": "read"}}}})
        bad_loss = dict(SCENARIOS, profiles={"front": {"reading": "read", "attentionLoss": 1.5, "motorLoss": 0.0},
                                             "rear": {"reading": "skip", "attentionLoss": 0.0, "motorLoss": 0.0}})
        bad_reading = dict(SCENARIOS, profiles={"front": {"reading": "fast", "attentionLoss": 0.0, "motorLoss": 0.0},
                                                "rear": {"reading": "skip", "attentionLoss": 0.0, "motorLoss": 0.0}})
        bad_manual = dict(SCENARIOS, scenarios={"mixed": {"manual": "L9", "seed": 7, "overrides": {}}})
        bad_override_key = dict(SCENARIOS, scenarios={"mixed": {"manual": "L4", "seed": 7,
                                                                "overrides": {"Rear": {"speed": 1}}}})
        for scenarios_doc in (bad_seed, bad_bool_seed, bad_role, bad_loss, bad_reading, bad_manual, bad_override_key):
            with self.subTest(scenarios=scenarios_doc["scenarios"] if scenarios_doc != SCENARIOS else "base"), \
                    tempfile.TemporaryDirectory() as temp:
                with self.assertRaises(ValueError):
                    self.run_fake_session(temp, retry="leave", scenario="mixed",
                                          experience_env=False, scenarios_doc=scenarios_doc)
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaises(ValueError):
                self.run_fake_session(temp, retry="leave", scenario="missing", experience_env=False)
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaises(ValueError):
                self.run_fake_session(temp, retry="leave", scenario="mixed")

    def test_choice_retry_carries_state_into_extra_round(self):
        with tempfile.TemporaryDirectory() as temp:
            out, model, exchanges = self.run_fake_session(temp, retry="retry", decision="choice")
            trial_id = "trial"
            first_root = out / "agent" / trial_id
            second_root = out / "experience" / "round-2" / "agent" / trial_id
            self.assertEqual(2, len(exchanges))
            seed = json.loads((second_root / "experience.seed.json").read_text(encoding="utf-8"))
            self.assertEqual("outcome", seed["Front"]["episodes"][-1]["event"])
            self.assertTrue(all(item["role"] == "Front" for item in seed["Front"]["episodes"]))
            identity = json.loads((second_root / "identity.json").read_text(encoding="utf-8"))
            self.assertEqual(2, identity["identity"]["experience"]["round"])
            self.assertTrue(identity["identity"]["experience"]["carried"])
            self.assertTrue((first_root / "Front.experience.jsonl").exists())
            self.assertGreater(model.revisions, 0)


if __name__ == "__main__":
    unittest.main()
