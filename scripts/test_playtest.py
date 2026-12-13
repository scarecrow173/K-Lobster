# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from playtest import plan, live_report, summary


class PlaytestTest(unittest.TestCase):
    def make_fixture(self, root: Path):
        folder = root / "playtest"
        folder.mkdir()
        for name in ("x", "y"):
            (folder / f"{name}.json").write_text("{}", encoding="utf-8")
        return folder, {"roles": ["A", "B"], "personas": ["x", "y"], "offsets": [0, 0.1]}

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
        self.assertEqual({trials[0]["id"], trials[1]["id"]}, {row["id"] for row in report["pending"]})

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
