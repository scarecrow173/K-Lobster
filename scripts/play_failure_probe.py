"""Paired, stopped-clock probes from one failed round, using only one seat's public history."""
import argparse
import json
from pathlib import Path

import play_agent
import play_decider
from play_experience import SeatExperience
from play_nanojev import ChoiceProcess


def pairs(root, role, model, rules):
    trial = json.loads((root / "identity.json").read_text())["identity"]["trial"]
    player = play_agent.seat(trial, role)
    outcome = json.loads((root / "metrics.json").read_text())
    if outcome["clear"] or outcome["lives"] != 0:
        raise ValueError("expected a failed round with no lives left")
    rows = [json.loads(line) for line in (root / f"{role}.jsonl").read_text().splitlines()]
    if not rows or any(t["role"] != role for t in rows):
        raise ValueError("expected one seat's history")
    memory = SeatExperience(model, rules, player)
    before = memory.snapshot()
    for turn in rows:
        memory.record(turn)
    decision = memory.finish(outcome)
    after = memory.carried(outcome, decision)
    for label, snapshot in (("fresh", before), ("after_failure", after)):
        intent = play_agent.plan_intent(model, rules, role, player["motive"], None, experience=snapshot)
        yield label, dict(intent=intent), snapshot


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("round", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--folder", type=Path, required=True)
    parser.add_argument("--decider", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    rules = (args.folder / "agent.txt").read_text(encoding="utf8")
    model = play_agent.LocalModel(18087, "local")
    play_agent.write(args.output / "model.json", dict(upper=model.describe(),
                     lower=json.loads((args.decider / "model.verify.json").read_text())))
    probes = {}
    for role in ("Front", "Rear"):
        probes[role] = list(pairs(args.round, role, model, rules))
        play_agent.write(args.output / f"{role}.json", probes[role])
    engine = ChoiceProcess(args.decider.parent / "d3", play_decider.__file__, args.decider / "model")
    try:
        with (args.output / "scores.jsonl").open("w") as log:
            for role, conditions in probes.items():
                for line in (args.round / f"{role}.jsonl").read_text().splitlines():
                    t = json.loads(line)
                    if t["event"] not in ("choose", "vote"):
                        continue
                    request = {k: t[k] for k in ("role", "event", "question", "actions", "view", "criteria")}
                    for label, strategy, _ in conditions:
                        scores = engine.score(rules, strategy, request)
                        print(json.dumps(dict(role=role, at=t["view"]["elapsed"], label=label,
                                              action=max(scores, key=scores.get), scores=scores)), file=log)
    finally:
        engine.close()


if __name__ == "__main__":
    main()
