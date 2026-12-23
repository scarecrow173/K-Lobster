"""Replay accepted rider inputs with a fixed steering delay, without regenerating decisions."""
import argparse
import json
from pathlib import Path

from play_pipe import exchange
from play_session import read_inputs


def sweep(root):
    trial = dict(players={"Front": {}, "Rear": {}}, offset=0, variant="Hybrid", opponent="CPU",
                 controllers=dict(Front="recorded", Rear="recorded", Cat="cpu"))
    rows = read_inputs(root / "inputs.json", trial, trial["players"])
    metrics = json.loads((root / "metrics.json").read_text())
    driver = Path("games/tandem-rails/playtest/agent.luau")
    for ms in (0, -200, -100, 100, 200):
        shifted = [dict(row, at=row["at"] + ms / 1000)
                   if row["seat"] == "Rear" and row["action"] in ("Left", "Right") else row
                   for row in rows]
        trial["recording"] = sorted(shifted, key=lambda row: row["at"])
        result = exchange(driver, trial, None)
        if ms == 0 and any(result[key] != metrics[key] for key in ("score", "lives", "coins", "hits", "heals")):
            raise ValueError("baseline replay differs from recording")
        damage = [(round(e["at"], 3), e["kind"]) for e in result["events"]
                  if e["kind"] in ("row", "attack", "return") and e["value"]]
        yield dict(delayMs=ms, elapsed=result["elapsed"], score=result["score"], damage=damage)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("round", type=Path)
    print(json.dumps(list(sweep(parser.parse_args().round)), indent=2))
