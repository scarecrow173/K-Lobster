"""Synthetic sequential learning probes; only public observations enter prompts."""

import json
import sys
import time
from itertools import permutations
from pathlib import Path

from play_agent import LocalModel, TEXT, obj


LEARN = ("Update your short English notebook from the visible events, oldest first. "
         "Keep useful patterns and uncertainties. Do not invent observations.")
ACT = "Use the observations or notebook. Return only the requested answer. Use ? if unsure."


def probes():
    for goal in ("XXY", "YYX", "XYX", "YXY"):
        stream = "XXXYXYYYXXYYYXYXXXYY"
        events = [key + (" glow" if stream[:i + 1].endswith(goal) else " dim")
                  for i, key in enumerate(stream)]
        yield "sequence", events, [], "From reset, shortest X/Y input string to see glow? Give only X and Y characters or ?.", goal

    for priority in permutations(("running", "item", "person")):
        effects = dict(running="evade", item="take", person="talk")
        events = []
        for a, b in (("running", "item"), ("item", "person"), ("running", "person")):
            winner = min((a, b), key=priority.index)
            events.append(f"{a} + {b}: X -> {effects[winner]}")
        yield "priority", events, [], "running + item + person: X -> evade, take or talk?", effects[priority[0]]

    for old, new in (("X", "Y"), ("Y", "X")):
        base = [f"{old} -> glow", f"{new} -> dim"] * 3
        for stage, change, target in (
            ("single", [f"{old} -> dim"], old),
            ("switch", [f"{old} -> dim", f"{new} -> glow"] * 2, new),
        ):
            yield stage, base, change, "Which one button for glow, X or Y?", target


def run(path, window):
    model = LocalModel(18087, "local")
    identity = model.describe()
    with path.open("x", encoding="utf-8") as stream:
        for index, (stage, base, change, question, target) in enumerate(probes()):
            if stage == "sequence" and window:
                keys = "".join(event[0] for event in base)
                base = [dict(prior=keys[max(0, i-4):i], key=event[0], result=event[2:])
                        for i, event in enumerate(base)]
            options = ["X", "Y"]
            if stage == "priority":
                options = ["evade", "take", "talk"]
            field = TEXT if stage == "sequence" else {"type": "string", "enum": options + ["?"]}
            note = model.ask(LEARN, dict(events=base), obj(note=TEXT), 512)["note"]
            initial = note
            if change:
                note = model.ask(LEARN, dict(note=note, events=change), obj(note=TEXT), 512)["note"]
            events = base + change
            for mode, memory in (("history", events), ("state", note),
                                 ("combined", dict(note=note, recent=events[-2:]))):
                sent = dict(memory=memory, question=question)
                start = time.monotonic()
                answer = model.ask(ACT, sent, obj(answer=field), 128)["answer"].strip()
                row = dict(model=identity, case=index, stage=stage, mode=mode, sent=sent,
                           initial=initial, answer=answer, target=target, window=window,
                           inferenceSeconds=time.monotonic() - start)
                print(json.dumps(row), file=stream, flush=True)


def infer_suffix(events):
    """Shortest repeated suffix consistent with every visible glow and dim."""
    keys = ""
    samples = []
    for event in events:
        key, result = event.split()
        keys += key
        samples.append((keys, result == "glow"))
    positive = [prefix for prefix, glow in samples if glow]
    if len(positive) < 2:
        return "?"
    for size in range(1, len(positive[0]) + 1):
        suffix = positive[0][-size:]
        if all(prefix.endswith(suffix) == glow for prefix, glow in samples):
            return suffix
    return "?"


def execute(keys, gaps_ms, window_ms=250):
    if len(gaps_ms) != len(keys) - 1 or any(gap < 0 for gap in gaps_ms):
        raise ValueError("one nonnegative interval per transition required")
    active = keys[:1]
    for gap, key in zip(gaps_ms, keys[1:]):
        active = (active if gap <= window_ms else "") + key
    return active


def report(path):
    rows = iter(json.loads(line) for line in path.read_text(encoding="utf-8").splitlines())
    scores = {}
    for index, (stage, base, _, question, target) in enumerate(probes()):
        if stage == "sequence":
            inferred = infer_suffix(base)
            for gaps in ((150, 150), (150, 350)):
                control = scores.setdefault("suffix", {})
                key = str(gaps)
                control[key] = control.get(key, 0) + (
                    inferred == target and execute(inferred, gaps) == target)
        for mode in ("history", "state", "combined"):
            row = next(rows, None)
            if not row or (row["case"], row["mode"], row["target"], row["sent"]["question"]) != (
                    index, mode, target, question):
                raise ValueError("incomplete or mismatched trial")
            answer = row["answer"].casefold()
            correct = answer == target.casefold()
            counts = scores.setdefault(mode, {})
            counts[stage] = counts.get(stage, 0) + correct
            if stage == "sequence":
                for gaps in ((150, 150), (150, 350)):
                    key = str(gaps)
                    counts[key] = counts.get(key, 0) + (
                        correct and execute(answer, gaps) == target.casefold())
    if next(rows, None) is not None:
        raise ValueError("extra trials")
    return scores


if __name__ == "__main__":
    if sys.argv[1] == "report":
        print(json.dumps(report(Path(sys.argv[2]))))
    else:
        run(Path(sys.argv[1]), "--window" in sys.argv[2:])
