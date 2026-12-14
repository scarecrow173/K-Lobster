"""Run with mise exec -- uv run games/tandem-rails/playtest/compare.py CLASSIC_RUN ROUTES_RUN."""
import argparse
import hashlib
import json
import subprocess
import sys
from collections import Counter
from copy import deepcopy
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from play_feedback import replay_notes


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def write(path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8")


def summarize(folder, trials):
    counts = Counter()
    outcomes = {}
    rows = []
    for trial in trials:
        result = load(folder / (trial["id"] + ".json"))
        events = result["events"]
        hazards = [e for e in events if e["kind"] in ("row", "attack", "return")]
        hits = sum(e["value"] for e in hazards)
        heals = sum(e["value"] for e in events if e["kind"] == "heal")
        combos = [e["value"] for e in events if e["kind"] == "combo"]
        if result["mode"] != "Classic":
            if len(combos) != len(hazards) or sum(v > 0 and v % 3 == 0 for v in combos) * 100 != result["bonusScore"]:
                raise ValueError(f"Inconsistent combo score: {trial['id']}")
            counts["synced"] += sum(v > 0 for v in combos)
        if result["score"] != result["coins"] * 100 + result["lives"] * 50 + result["bonusScore"]:
            raise ValueError(f"Inconsistent score: {trial['id']}")
        if (result["id"] != trial["id"] or result["mode"] != trial["variant"]
                or len(hazards) != result["hazards"] or hits != result["hits"] or heals != result["heals"]
                or result["lives"] != result["initialLives"] - hits + heals
                or result["clear"] != (result["lives"] > 0)):
            raise ValueError(f"Inconsistent trial: {folder}/{trial['id']}")
        outcomes[trial["id"]] = result["clear"]
        rows.append((trial, result))
        counts.update(rounds=1, clears=int(result["clear"]), hits=hits, heals=heals,
                      hazards=len(hazards), score=result["score"], coins=result["coins"], bonusScore=result["bonusScore"])
        for event in events:
            kind, value = event["kind"], event["value"]
            if kind == "choice":
                counts[value] += 1
            elif kind == "input" and value in ("Right", "Left"):
                counts["steers"] += 1
            elif kind in ("row", "attack", "return"):
                counts[kind + "Hits"] += value
                counts[kind + "Checks"] += 1
    counts["meanScore"] = counts.pop("score") / counts["rounds"]
    counts["meanBaseScore"] = counts["meanScore"] - counts["bonusScore"] / counts["rounds"]
    replay_notes(folder, rows)
    return counts, outcomes


def compare(classic, routes):
    base, test = (load(p / "manifest.json") for p in (classic, routes))
    trials = test["trials"]
    if (not trials or any(t["variant"] != "Routes" for t in trials)
            or [dict(t, variant="Classic") for t in trials] != base["trials"]
            or test["sources"] != base["sources"]):
        raise ValueError("Use matched Classic and Routes runs from the same sources")
    for source, digest in test["sources"].items():
        if hashlib.sha256(Path(source).read_bytes()).hexdigest() != digest:
            raise ValueError(f"Source changed since replay: {source}")
    control, before = summarize(classic, base["trials"])
    adaptive, after = summarize(routes, trials)
    report = dict(classic=control, routes=adaptive, baseline=classic.name, run=routes.name,
                  evaluator=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                  gained=[k for k in after if after[k] and not before[k]],
                  lost=[k for k in after if before[k] and not after[k]])
    for strategy in ("safe", "bonus"):
        out = routes / ("forced-" + strategy)
        out.mkdir(exist_ok=True)
        forced = deepcopy(trials)
        for trial in forced:
            trial["players"]["Front"]["routeStrategy"] = strategy
        write(out / "manifest.json", dict(test, trials=forced))
        write(out / "plan.json", forced)
        subprocess.run(["lune", "run", Path(__file__).with_name("replay.luau"), out / "plan.json", out], check=True)
        totals, _ = summarize(out, forced)
        if not totals[strategy] or any(totals[k] for k in ("safe", "bonus", "heal") if k != strategy):
            raise ValueError(f"Unexpected choices for forced {strategy}")
        report["forced-" + strategy] = totals
    write(routes / "evaluation.json", report)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("classic", type=Path)
    parser.add_argument("routes", type=Path)
    args = parser.parse_args()
    compare(args.classic, args.routes)
