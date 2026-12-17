"""Offline diagnostics for a completed Lune trial directory, including its retry."""

import json
import sys
from pathlib import Path

from audit import timing


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def signals(turns):
    matches = total = 0
    for turn in turns:
        view = turn["view"]
        if turn["event"] == "track":
            expected = "Ping" + view["nextLane"]
        elif turn["event"] == "cat":
            expected = {"Tackle": "PingJump", "Punch": "PingGuard"}[view["attack"]]
        else:
            continue
        if expected not in turn["actions"]:
            raise ValueError(f"unexpected signal vocabulary: {expected}")
        matches += turn["action"] == expected
        total += 1
    return dict(matching=matches, opportunities=total)


def summarize(root):
    identity = read(root / "identity.json")["identity"]
    result = read(root / "result.json")
    report = {key: result[key] for key in ("clear", "score", "hits", "elapsed")}
    report["trial"] = identity["trial"]["id"]
    report["scenario"] = identity.get("scenario", identity.get("exposure"))
    for role in ("Front", "Rear"):
        turns = [json.loads(line) for line in (root / f"{role}.jsonl").read_text(encoding="utf-8").splitlines()]
        actions = [e["value"] for e in result["events"] if e["role"] == role and e["kind"] == "decisionInput"]
        if actions != [t["action"] for t in turns] or any(t["role"] != role for t in turns):
            raise ValueError(f"{role}: decisions differ from game log")
        seat = report[role] = dict(decisions=len(turns), signals=signals(turns))
        for field in ("attentionMiss", "motorMiss", "missedDeadline"):
            values = [t[field] for t in turns if t.get(field) is not None]
            seat[field] = sum(values) if values else None
        if any(t["event"] == "defend" for t in turns):
            seat["timing"] = [timing(turns, delay) for delay in (0, 1)]
    return report


def session(root):
    rounds = [summarize(root)]
    if (root / "experience.json").exists():
        state = read(root / "experience.json")
        if state.get("nextRound"):
            retry = root.parent.parent / "experience" / "round-2" / "agent" / root.name
            if read(retry / "experience.seed.json") != state["carried"]:
                raise ValueError("retry seed differs from carried experience")
            rounds.append(summarize(retry))
    return rounds


if __name__ == "__main__":
    print(json.dumps(session(Path(sys.argv[1])), ensure_ascii=False, indent=2))
