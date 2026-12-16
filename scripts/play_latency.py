"""Measure live input deadlines, including scheduling lag and censored timeouts."""
import argparse
import json
import math
import statistics
from collections import Counter
from pathlib import Path

from play_contract import read


def summarize(turns):
    # A timeout records how long we waited, not when the model finally finished.
    completed = sorted(t["inferenceSeconds"] * 1000 for t in turns if not t["missedDeadline"])
    margins = [1000 * (t["budget"] - t["startLagSeconds"] - t["inferenceSeconds"])
               for t in turns if not t["missedDeadline"]]
    return dict(turns=len(turns), missed=sum(t["missedDeadline"] for t in turns),
                prewarmed=sum(t.get("prewarmed", False) for t in turns),
                causes=dict(Counter(t["deadlineCause"] for t in turns if t["missedDeadline"])),
                minBudgetMs=round(min(t["budget"] for t in turns) * 1000, 2),
                completedMedianMs=round(statistics.median(completed), 2) if completed else None,
                completedP95Ms=round(completed[math.ceil(.95 * len(completed)) - 1], 2) if completed else None,
                minCompletedMarginMs=round(min(margins), 2) if margins else None)


def report(root):
    identity = read(root / "identity.json")["identity"]
    result = read(root / "result.json")
    if identity["clock"] != "realtime" or identity["decision"] != "choice":
        raise ValueError(f"{root}: expected real-time Choice run")
    turns = []
    for role in identity["trial"]["team"]:
        rows = [json.loads(line) for line in (root / f"{role}.jsonl").read_text(encoding="utf-8").splitlines()]
        recorded = [(round(e["at"], 3), e["value"]) for e in result["events"]
                    if e["kind"] == "decisionInput" and e["role"] == role]
        if (not rows or any(t["role"] != role for t in rows)
                or recorded != [(t["view"]["elapsed"], t["action"]) for t in rows]):
            raise ValueError(f"{root}: incomplete or misattributed turns for {role}")
        turns.extend(rows)
    startup = root / "startup.json"
    return dict(path=str(root), trial=identity["trial"]["id"], variant=identity["trial"]["variant"],
                classifier=identity["runtime"]["classifier"], encoding=identity["runtime"].get("encoding", "raw"),
                startup=read(startup) if startup.exists() else None, protocol=identity["protocol"],
                prewarmChoice=identity["runtime"].get("prewarmChoice", False),
                prewarmDecider=identity["runtime"].get("prewarmDecider", False),
                outcome={k: result[k] for k in ("clear", "elapsed", "score", "hits") if k in result},
                total=summarize(turns),
                events={name: summarize([t for t in turns if t["event"] == name])
                        for name in sorted({t["event"] for t in turns})})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trials", nargs="+", type=Path)
    print(json.dumps([report(path) for path in parser.parse_args().trials], indent=2, allow_nan=False))
