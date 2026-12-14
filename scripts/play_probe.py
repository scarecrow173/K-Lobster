"""Compare scorers on identical seat observations, without teaching them the recorded actions."""
import argparse
import hashlib
import json
import math
import statistics
import time
from collections import Counter
from contextlib import ExitStack
from functools import partial
from pathlib import Path

import play_choice
import play_contract
import play_decider
import play_nanojev
from play_agent import LocalModel
from play_pipe import exchange


def restore(folder, run):
    report = play_contract.read(run / "assessment.json")
    identity = report["identity"]
    trial = identity["trial"]
    if identity["brain"] != "worker" or identity["decision"] != "direct":
        raise ValueError("use a completed Worker Direct trajectory")
    turns = {role: iter((run / f"{role}.jsonl").read_text(encoding="utf-8").splitlines())
             for role in trial["team"]}
    cases = []

    def replay(request):
        recorded = json.loads(next(turns[request["role"]]))
        if (any(request[k] != recorded[k] for k in ("role", "event", "actions", "view"))
                or recorded["action"] not in request["actions"]):
            raise ValueError("the adapter no longer reproduces this trajectory")
        cases.append((request, recorded["action"]))
        return recorded["action"]

    result = exchange(folder / "agent.luau", trial, replay)
    if result != play_contract.read(run / "result.json") or any(next(it, None) for it in turns.values()):
        raise ValueError("trajectory changed; record a fresh reference")
    return trial, cases


def openjev_score(engine, rules, strategy, request):
    result = engine.predict(play_nanojev.choice_input(rules, strategy, request))
    return result["answers"]["action"]["probabilities"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="game playtest folder")
    parser.add_argument("reference", type=Path, help="completed Worker Direct trial folder")
    parser.add_argument("output", type=Path)
    models = parser.add_mutually_exclusive_group()
    models.add_argument("--nanojev", type=Path)
    models.add_argument("--decider", type=Path, help="offline local bundle; run with its environment")
    models.add_argument("--openjev", type=Path, help="local OpenJev artifact; run in its inference environment")
    parser.add_argument("--port", type=int, default=18087)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("choose a new output path; never overwrite results")
    trial, cases = restore(args.folder, args.reference)
    events = play_contract.load(args.folder, trial["team"])
    rules = (args.folder / "agent.txt").read_text(encoding="utf-8")
    with ExitStack() as stack:
        if args.decider:
            started = time.perf_counter()
            score = play_decider.scorer(args.decider)
            runtime = dict(weights=args.decider.name, loadSeconds=time.perf_counter() - started)
        elif args.openjev:
            if not (args.openjev / "manifest.json").is_file():
                parser.error("--openjev requires a local model directory with manifest.json")
            from openjev.runtime.engine import DecisionEngine

            engine = DecisionEngine(str(args.openjev.resolve()), execution_mode="expanded")
            score = partial(openjev_score, engine)
            runtime = dict(weights="OpenJev", execution="expanded",
                           manifestSha256=hashlib.sha256((args.openjev / "manifest.json").read_bytes()).hexdigest())
        elif args.nanojev:
            model = play_nanojev.NanoJev(args.nanojev)
            stack.callback(model.close)
            score = model.score
            runtime = dict(weights="NanoJev", sha256=play_nanojev.WEIGHTS)
        else:
            runtime = LocalModel(args.port, "local").describe()
            score = partial(play_choice.classify, args.port)
        semantic = play_contract.semantic_scorer(events, score)
        rows = []
        for i, (request, reference) in enumerate(cases):
            role = request["role"]
            goal = {"objective": trial["players"][role]["motive"]}
            pair = [("raw", score), ("semantic", semantic)]
            for encoding, scorer in pair[::1 if i % 2 == 0 else -1]:
                start = time.perf_counter()
                probs = scorer(rules, goal, request)
                ms = 1000 * (time.perf_counter() - start)
                if (not isinstance(probs, dict) or set(probs) != set(request["actions"])
                        or not all(type(p) in (int, float) and 0 <= p <= 1 for p in probs.values())
                        or not math.isclose(sum(probs.values()), 1, abs_tol=1e-5)):
                    raise ValueError(f"invalid distribution at case {i} ({encoding})")
                action = max(probs, key=probs.get)
                rows.append(dict(index=i, role=role, event=request["event"], encoding=encoding,
                                 reference=reference, selected=action, probabilities=probs, ms=round(ms, 3),
                                 budgetMs=request["budget"] * 1000))
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("x", encoding="utf-8") as file:
            json.dump(dict(reference=str(args.reference), runtime=runtime, events=events, rows=rows), file,
                      indent=2, ensure_ascii=False)
    for encoding in ("raw", "semantic"):
        group = [row for row in rows if row["encoding"] == encoding]
        same = [r for r in group if r["selected"] == r["reference"]]
        print(encoding, "agreement", len(same), "/", len(group), "median ms", statistics.median(r["ms"] for r in group))
        print("matched", dict(Counter(r["event"] for r in same)), "of", dict(Counter(r["event"] for r in group)))


if __name__ == "__main__":
    main()
