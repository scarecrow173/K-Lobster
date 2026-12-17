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


def guides(target):
    return ("", "There are combos.", "A sequence of buttons can trigger a glow.",
            f"Example: press {target} to trigger a glow.",
            f"Press {target} in order, no more than 250 ms apart, to trigger a glow.")


def exposure(model, path):
    identity = model.describe()
    for index, (stage, events, _, _, target) in enumerate(probes()):
        if stage != "sequence":
            continue
        for level, guide in enumerate(guides(target)):
            for policy in (("skip", "read", "choose") if level else ("absent",)):
                choice = policy
                if policy == "choose":
                    choice = model.ask("Choose whether to read the optional controls guide before playing.",
                                       dict(goal="Make the light glow", buttons=["X", "Y"]),
                                       obj(choice={"type": "string", "enum": ["read", "skip"]}), 64)["choice"]
                shown = {"manual": guide} if choice == "read" else {}
                memory = dict(shown)
                trace = []
                for phase, batch in (("start", []), ("practice", events[:10]), ("later", events[10:])):
                    if batch:
                        observation = dict(memory=memory, events=batch)
                        note = model.ask(LEARN + " Use one sentence, at most 30 words.",
                                         observation, obj(note=TEXT), 1024)["note"]
                        memory = dict(note=note, recent=batch[-2:])
                    sent = dict(memory=memory, buttons=["X", "Y"],
                                goal="Make the light glow from reset. Give only your X/Y inputs or ? if unsure.")
                    answer = model.ask(ACT, sent, obj(answer=TEXT), 512)["answer"].strip()
                    trace.append(dict(phase=phase, events=batch, sent=sent, answer=answer))
                print(json.dumps(dict(model=identity, case=index, level=level, policy=policy,
                                      choice=choice, trace=trace, target=target)), file=path, flush=True)


def exposure_report(path):
    expected = {(i, level, policy): (events, target)
                for i, (stage, events, _, _, target) in enumerate(probes()) if stage == "sequence"
                for level in range(len(guides(target)))
                for policy in (("skip", "read", "choose") if level else ("absent",))}
    scores = {}
    identity = None
    for line in path.read_text(encoding="utf-8").splitlines():
        row = json.loads(line)
        key = row["case"], row["level"], row["policy"]
        if key not in expected:
            raise ValueError(f"unexpected or repeated exposure {key}")
        events, target = expected.pop(key)
        identity = identity or row["model"]
        choice = row["choice"]
        allowed = ("read", "skip") if key[2] == "choose" else (key[2],)
        if choice not in allowed or row["model"] != identity or row["target"] != target:
            raise ValueError(f"mismatched exposure {key}")
        shown = {"manual": guides(target)[key[1]]} if choice == "read" else {}
        trace = row["trace"]
        if (trace[0]["sent"]["memory"] != shown
                or [t["phase"] for t in trace] != ["start", "practice", "later"]
                or [t["events"] for t in trace] != [[], events[:10], events[10:]]):
            raise ValueError(f"mismatched observations {key}")
        counts = scores.setdefault(f"L{key[1]}-{key[2]}", dict(read=0, start=0, practice=0, later=0))
        counts["read"] += choice == "read"
        for turn in trace:
            counts[turn["phase"]] += turn["answer"].upper() == target
    if expected:
        raise ValueError("incomplete exposure comparison")
    return scores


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
    for index, (stage, _, _, question, target) in enumerate(probes()):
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
    elif sys.argv[1] == "exposure-report":
        print(json.dumps(exposure_report(Path(sys.argv[2]))))
    elif sys.argv[1] == "exposure":
        with Path(sys.argv[2]).open("x", encoding="utf-8") as stream:
            exposure(LocalModel(18087, "local"), stream)
    else:
        run(Path(sys.argv[1]), "--window" in sys.argv[2:])
