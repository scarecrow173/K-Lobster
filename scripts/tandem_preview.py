"""Compare preview windows in isolated copies of the Hybrid simulation."""
import json
import shutil
import tempfile
from pathlib import Path

from play_pipe import exchange

GAME = Path("games/tandem-rails")


def compare():
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        for name in ("src/shared/GameConfig.luau", "src/shared/Round.luau", "playtest/policy.luau",
                     "playtest/agent.luau", "playtest/playRound.luau", "playtest/seat_protocol.py",
                     "playtest/seat_rules.py"):
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(GAME / name, root / name)
        config = root / "src/shared/GameConfig.luau"
        original = config.read_text(encoding="utf8")
        marker = "SegmentPreviewWindows = table.freeze({ 1.75, 1.65, 1.55, 1.45, 1.35 })"
        if original.count(marker) != 1:
            raise ValueError("review the current level windows before repeating the experiment")
        for advance in (0, 100):
            config.write_text(original.replace(marker, marker.replace("1.35", "1.45")) if advance else original,
                              encoding="utf8")
            for course in ("Steady", "Risk"):
                for delay in (0, 50, 100, 150, 200):
                    players = {}
                    for role, persona in (("Front", "novice-adult"), ("Rear", "regular-adult")):
                        profile = json.loads((GAME / "playtest" / f"{persona}.json").read_text(encoding="utf8"))
                        players[role] = dict(profile, courseStrategy=course)
                    players["Rear"]["reaction"] += delay / 1000
                    trial = dict(players=players, offset=0, variant="Hybrid", opponent="CPU",
                                 controllers=dict(Front="fixed-policy", Rear="fixed-policy", Cat="cpu"))
                    result = exchange(root / "playtest/agent.luau", trial, None)
                    events = result["events"]
                    yield dict(advance=advance, course=course, delay=delay, score=result["score"],
                               elapsed=round(result["elapsed"], 3), clear=result["clear"],
                               levels=[e["value"] for e in events if e["kind"] == "level"],
                               signals=[round(e["at"], 3) for e in events if e["kind"] == "input"
                                        and e["role"] == "Front" and e["value"].startswith("Ping")],
                               damage=[round(e["at"], 3) for e in events if e["kind"] == "damage"])


if __name__ == "__main__":
    print(json.dumps(list(compare()), indent=2))
