"""Predict visible effects from seat-local examples, without game rules."""

import json
import sys
from pathlib import Path

from play_agent import LocalModel, TEXT, obj


MODES = ("recent", "history", "derived-state", "derived-combined")
LEARN = ("Write a short English note for yourself about which conditions change button "
         "effects. Preserve exact button sequences and observed outcomes. Use only examples.")
PREDICT = ("Predict the visible effect of the final button using your memory. "
           "prior lists earlier presses oldest first. Return unsure if ambiguous.")


def trials():
    for field, values, button, effects in (
        ("prior", (["X", "X"], ["Y", "X"]), "Y", ("combo", "normal")),
        ("movement", ("running", "still"), "X", ("evade", "jump")),
        ("near", ("item", "person"), "X", ("pick up", "talk")),
    ):
        for flip in (0, 1):
            for order in (0, 1):
                def example(i, room):
                    return {field: values[i], "button": button, "room": room}

                episodes = [dict(example(i, room), effect=effects[i ^ flip])
                            for i in (order, 1 - order) for room in ("A", "B")]
                queries = [(example(i, "C"), effects[i ^ flip]) for i in (0, 1)]
                yield field, flip, order, episodes, queries, effects


def run(path):
    model = LocalModel(18087, "local")
    identity = model.describe()
    with path.open("x", encoding="utf-8") as stream:
        for field, flip, order, episodes, queries, effects in trials():
            note = model.ask(LEARN, {"episodes": episodes}, obj(note=TEXT), 256)["note"]
            memories = (episodes[-2:], episodes, note, dict(note=note, recent=episodes[-2:]))
            schema = obj(effect={"type": "string", "enum": [*effects, "unsure"]})
            for mode, memory in zip(MODES, memories):
                for current, target in queries:
                    sent = dict(memory=memory, current=current)
                    answer = model.ask(PREDICT, sent, schema, 64)["effect"]
                    row = dict(model=identity, field=field, flip=flip, order=order,
                               episodes=episodes, note=note, mode=mode, sent=sent,
                               answer=answer, target=target)
                    print(json.dumps(row), file=stream, flush=True)


def report(path):
    rows = iter(json.loads(line) for line in path.read_text(encoding="utf-8").splitlines())
    scores = {}
    for field, flip, order, episodes, queries, effects in trials():
        for mode in MODES:
            counts = scores.setdefault(field, {}).setdefault(mode, [0, 0, 0])
            hits = []
            for current, target in queries:
                row = next(rows, None)
                if not row or (row["field"], row["flip"], row["order"], row["mode"],
                               row["episodes"], row["sent"]["current"], row["target"]) != (
                        field, flip, order, mode, episodes, current, target):
                    raise ValueError("missing or mismatched trial")
                hits.append(row["answer"] == target)
            counts[flip] += sum(hits)
            counts[2] += int(all(hits))
    if next(rows, None) is not None:
        raise ValueError("extra trials")
    return scores


if __name__ == "__main__":
    if sys.argv[1] == "report":
        print(json.dumps(report(Path(sys.argv[2]))))
    else:
        run(Path(sys.argv[1]))
