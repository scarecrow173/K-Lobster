# /// script
# requires-python = ">=3.11"
# ///
import inspect
import math
import unittest
from unittest.mock import patch

from play_choice import ChoiceRuntime, loss_draw


class MotorLossTest(unittest.TestCase):
    def runtime(self, scorer=None, plan=None, realtime=False, **kwargs):
        def default_scorer(rules, strategy, request):
            return {"Wait": 0.25, "Go": 0.75}

        runtime = ChoiceRuntime(0, "rules", realtime, plan or (lambda *args: "goal"),
                                scorer or default_scorer, **kwargs)
        self.addCleanup(runtime.close)
        runtime.start(["seat"])
        return runtime

    def request(self, **view):
        state = dict(elapsed=1.0)
        state.update(view)
        return dict(role="seat", event="steer", actions=["Go", "Wait"], view=state, budget=1.0)

    def test_loss_parameters_are_keyword_only_and_validated(self):
        parameters = inspect.signature(ChoiceRuntime.__init__).parameters
        for name in ("attention_loss", "motor_loss", "seed"):
            self.assertEqual(inspect.Parameter.KEYWORD_ONLY, parameters[name].kind)
        for field in ("attention_loss", "motor_loss"):
            for bad in (-0.1, 1.1, math.nan, math.inf, "0.5", True):
                with self.subTest(field=field, bad=bad), self.assertRaises(ValueError):
                    ChoiceRuntime(0, "rules", False, lambda *args: "goal", **{field: bad})
        for bad in ("1", 0.5, True):
            with self.subTest(seed=bad), self.assertRaises(ValueError):
                ChoiceRuntime(0, "rules", False, lambda *args: "goal", seed=bad)

    def test_loss_draw_is_deterministic_and_keyed(self):
        base = (7, "seat", "steer", 1.25, "attention")
        first = loss_draw(*base)
        self.assertEqual(first, loss_draw(*base))
        self.assertEqual(loss_draw(7, "seat", "steer", 1, "attention"),
                         loss_draw(7, "seat", "steer", 1.0, "attention"))
        self.assertGreaterEqual(first, 0.0)
        self.assertLess(first, 1.0)
        variants = [
            (8, "seat", "steer", 1.25, "attention"),
            (7, "other", "steer", 1.25, "attention"),
            (7, "seat", "defend", 1.25, "attention"),
            (7, "seat", "steer", 2.0, "attention"),
            (7, "seat", "steer", 1.25, "motor"),
        ]
        draws = {loss_draw(*key) for key in (base, *variants)}
        self.assertEqual(6, len(draws))

    def test_attention_miss_removes_ping_before_paused_scoring_and_planning(self):
        planned, scored = [], []

        def plan(role, request, recent):
            if request is not None:
                planned.append((dict(request["view"]), [dict(item["view"]) for item in recent]))
            return "goal"

        def scorer(rules, strategy, request):
            scored.append(dict(request["view"]))
            return {"Wait": 0.25, "Go": 0.75}

        runtime = self.runtime(scorer, plan, attention_loss=1.0, seed=11)
        original = dict(self.request(ping="→ 右", lane="Center"), replan=True)
        turn = runtime.act(original, [])

        self.assertNotIn("ping", scored[0])
        self.assertEqual("Center", scored[0]["lane"])
        self.assertNotIn("ping", planned[0][0])
        self.assertNotIn("ping", turn["view"])
        self.assertIn("ping", original["view"])
        self.assertTrue(turn["attentionMiss"])

        runtime.act(dict(self.request(elapsed=2.0), replan=True), [turn])
        self.assertNotIn("ping", planned[-1][1][0])

    def test_attention_miss_removes_ping_before_realtime_scoring_and_planning(self):
        planned, scored = [], []

        def plan(role, request, recent):
            if request is not None:
                planned.append(dict(request["view"]))
            return "goal"

        def scorer(rules, strategy, request):
            scored.append(dict(request["view"]))
            return {"Wait": 0.25, "Go": 0.75}

        runtime = self.runtime(scorer, plan, realtime=True, attention_loss=1.0, seed=12)
        turn = runtime.act(dict(self.request(elapsed=0.0, ping="ジャンプ！"), replan=True, epoch=1), [])
        runtime.updates["seat"][1].result(timeout=1)

        self.assertNotIn("ping", scored[0])
        self.assertNotIn("ping", planned[0])
        self.assertNotIn("ping", turn["view"])
        self.assertTrue(turn["attentionMiss"])

    def test_attention_without_visible_ping_leaves_observation_unchanged(self):
        scored = []

        def scorer(rules, strategy, request):
            scored.append(dict(request["view"]))
            return {"Wait": 0.25, "Go": 0.75}

        runtime = self.runtime(scorer, attention_loss=1.0, seed=13)
        for ping in (None, ""):
            view = dict(elapsed=1.0, lane="Center")
            if ping is not None:
                view["ping"] = ping
            request = dict(role="seat", event="steer", actions=["Go", "Wait"], view=view)
            turn = runtime.act(request, [])
            self.assertEqual(view, scored[-1])
            self.assertEqual(view, turn["view"])
            self.assertFalse(turn["attentionMiss"])

    def test_motor_miss_waits_but_preserves_intended_action_and_confidence(self):
        runtime = self.runtime(motor_loss=1.0, seed=21)
        turn = runtime.act(self.request(ping="→ 右"), [])
        self.assertEqual("Wait", turn["action"])
        self.assertEqual("Go", turn["intendedAction"])
        self.assertTrue(turn["motorMiss"])
        self.assertEqual(0.75, turn["confidence"])
        self.assertEqual({"Wait": 0.25, "Go": 0.75}, turn["probabilities"])

    def test_motor_miss_never_rewrites_voluntary_wait_or_missing_wait(self):
        def waits(rules, strategy, request):
            return {"Wait": 0.9, "Go": 0.1}

        runtime = self.runtime(waits, motor_loss=1.0, seed=22)
        voluntary = runtime.act(self.request(), [])
        self.assertEqual("Wait", voluntary["action"])
        self.assertFalse(voluntary["motorMiss"])
        self.assertNotIn("intendedAction", voluntary)
        self.assertEqual(0.9, voluntary["confidence"])

        def no_wait(rules, strategy, request):
            return {"Go": 0.6, "Jump": 0.4}

        runtime = self.runtime(no_wait, motor_loss=1.0, seed=22)
        request = self.request()
        request["actions"] = ["Go", "Jump"]
        unavailable = runtime.act(request, [])
        self.assertEqual("Go", unavailable["action"])
        self.assertFalse(unavailable["motorMiss"])
        self.assertNotIn("intendedAction", unavailable)

    def test_motor_miss_never_applies_after_deadline(self):
        calls = []

        def scorer(rules, strategy, request):
            calls.append(request)
            return {"Wait": 0.25, "Go": 0.75}

        runtime = self.runtime(scorer, realtime=True, motor_loss=1.0, seed=23)
        runtime.origin -= 10
        turn = runtime.act(self.request(), [])
        self.assertEqual([], calls)
        self.assertEqual("Wait", turn["action"])
        self.assertTrue(turn["missedDeadline"])
        self.assertFalse(turn["motorMiss"])
        self.assertNotIn("intendedAction", turn)
        self.assertIsNone(turn["confidence"])

    def test_attention_and_motor_stages_are_independent_and_compose(self):
        keys = []

        def fake_draw(seed, seat, event, elapsed, stage):
            keys.append((seed, seat, event, elapsed, stage))
            return draws[stage]

        runtime = self.runtime(attention_loss=0.5, motor_loss=0.5, seed=31)
        scenarios = [
            (dict(attention=0.0, motor=0.25), True, True),
            (dict(attention=0.75, motor=0.0), False, True),
            (dict(attention=0.0, motor=0.75), True, False),
        ]
        for draws, expected_attention, expected_motor in scenarios:
            keys.clear()
            with patch("play_choice.loss_draw", side_effect=fake_draw):
                turn = runtime.act(self.request(ping="→ 右"), [])
            self.assertEqual([
                (31, "seat", "steer", 1.0, "attention"),
                (31, "seat", "steer", 1.0, "motor"),
            ], keys)
            self.assertEqual(expected_attention, turn["attentionMiss"])
            self.assertEqual(expected_motor, turn["motorMiss"])
            self.assertEqual(expected_motor, "intendedAction" in turn)
            self.assertEqual(expected_attention, "ping" not in turn["view"])
            self.assertEqual("Wait" if expected_motor else "Go", turn["action"])

    def test_zero_losses_keep_default_result_shape(self):
        runtime = self.runtime()
        turn = runtime.act(self.request(ping="→ 右"), [])
        self.assertEqual("Go", turn["action"])
        self.assertIn("ping", turn["view"])
        self.assertNotIn("attentionMiss", turn)
        self.assertNotIn("motorMiss", turn)
        self.assertNotIn("intendedAction", turn)


if __name__ == "__main__":
    unittest.main()
