"""Controlled, synthetic control-learning probes. No gameplay labels in model input."""

import json
import sys
import time
from pathlib import Path

from play_agent import LocalModel, obj


MODES = ("none", "text", "state", "counts", "history", "combined", "recent")


def represent(history, mode):
    if mode not in MODES:
        raise ValueError(mode)
    counts = {}
    for button, effect in history:
        observed = counts.setdefault(button, {})
        observed[effect] = observed.get(effect, 0) + 1
    counts = {b: dict(sorted(values.items())) for b, values in sorted(counts.items())}
    state = {button: next(iter(values)) if len(values) == 1 else "conflicting"
             for button, values in counts.items()}
    return {
        "none": None,
        "text": " ".join(f"I pressed {b} and saw {e}." for b, e in history),
        "state": state,
        "counts": counts,
        "history": [dict(button=b, observed=e) for b, e in history],
        "combined": dict(state=state, recent=[list(pair) for pair in history[-2:]]),
        "recent": [list(pair) for pair in history[-2:]],
    }[mode]


def cases():
    for jump, guard in (("X", "Y"), ("Y", "X")):
        clear = [(jump, "jump"), (guard, "guard")]
        old = [(guard, "jump"), (jump, "guard")]
        for stage, history in (
            ("unknown", []), ("observed", clear), ("obsolete", old),
            ("corrected", old + clear), ("reverse", clear + old),
            ("retry", clear + clear),
        ):
            for buttons in (["X", "Y"], ["Y", "X"]):
                yield stage, history, buttons, guard if stage == "reverse" else jump


def run(model, output):
    schema = obj(button={"type": "string", "enum": ["X", "Y", "unsure"]})
    prompt = ("You want to jump. Which button would you use? Bindings may change. "
              "Use only your own observations. If there is no evidence answer unsure.")
    identity = model.describe()
    with output.open("x", encoding="utf-8") as stream:
        for index, (stage, history, buttons, expected) in enumerate(cases()):
            for offset in range(len(MODES)):
                mode = MODES[(index + offset) % len(MODES)]
                data = dict(buttons=buttons, memory=represent(history, mode))
                start = time.monotonic()
                answer = model.ask(prompt, data, schema, 64)["button"]
                elapsed = time.monotonic() - start
                row = dict(case=index, stage=stage, mode=mode, sent=data, answer=answer,
                           model=identity, inferenceSeconds=elapsed,
                           target="unsure" if not history else expected)
                print(json.dumps(row), file=stream, flush=True)


def report(path):
    cases_by_id = list(cases())
    seen = set()
    totals = {mode: {} for mode in MODES}
    for line in path.read_text(encoding="utf-8").splitlines():
        row = json.loads(line)
        index, mode = row["case"], row["mode"]
        stage, history, buttons, expected = cases_by_id[index]
        key = index, mode
        if (key in seen or index < 0 or row["stage"] != stage
                or row["sent"] != dict(buttons=buttons, memory=represent(history, mode))):
            raise ValueError(f"duplicate or mismatched probe {key}")
        seen.add(key)
        scores = totals[mode].setdefault(stage, [])
        scores.append(row["answer"] == (expected if history else "unsure"))
    if len(seen) != len(cases_by_id) * len(MODES):
        raise ValueError("incomplete comparison")
    return {mode: {stage: [sum(scores), len(scores)] for stage, scores in stages.items()}
            for mode, stages in totals.items()}


if __name__ == "__main__":
    if sys.argv[1] == "report":
        print(json.dumps(report(Path(sys.argv[2]))))
    else:
        run(LocalModel(18087, "local"), Path(sys.argv[1]))
