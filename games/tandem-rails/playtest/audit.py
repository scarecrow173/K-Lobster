"""Offline checks against a single seat's recorded decision opportunities."""
import argparse
import json
import math
import statistics
from pathlib import Path


def seconds(value):
    if type(value) not in (float, int) or not math.isfinite(value) or value < 0:
        raise ValueError("expected nonnegative finite seconds")
    return value


def timing(turns, delay):
    seconds(delay)
    blocked, lost, tested = [], [], 0
    for index, turn in enumerate(turns, 1):
        if turn["event"] != "defend":
            continue
        tested += 1
        impact = seconds(turn["view"]["secondsLeft"])
        budget = seconds(turn["budget"])
        # A delayed cue shifts the earliest input. Late actions can be retimed.
        if budget > impact:
            blocked.append(index)
        elif budget + delay > impact:
            lost.append(index)
    if not tested:
        raise ValueError("no defense opportunities")
    return dict(tested=tested, alreadyBlocked=blocked, newlyBlocked=lost, delaySeconds=delay)


def calibrate(turns, samples):
    seen, matches, groups = set(), 0, {}
    for sample in samples:
        index = sample["turn"]
        if type(index) is not int or not 1 <= index <= len(turns) or index in seen:
            raise ValueError("expected unique 1-based turn")
        seen.add(index)
        turn = turns[index - 1]
        if any(sample[k] != turn[k] for k in ("role", "event", "view", "actions")):
            raise ValueError(f"turn {index}: different observation or options")
        action = sample["action"]
        if action not in turn["actions"] or turn["action"] not in turn["actions"]:
            raise ValueError(f"turn {index}: invalid action")
        matches += action == turn["action"]
        if action != "Wait":
            groups.setdefault(turn["event"], []).append(seconds(sample["reactionSeconds"]))
    if not seen:
        raise ValueError("no matched human turns")
    return dict(matched=len(seen), total=len(turns), agreement=matches / len(seen),
                suggestedSeconds={k: statistics.median(v) for k, v in groups.items()})


def read(path):
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--delay", type=float)
    mode.add_argument("--human", type=Path)
    args = parser.parse_args()
    rows = read(args.trace)
    report = calibrate(rows, read(args.human)) if args.human else timing(rows, args.delay)
    print(json.dumps(report, allow_nan=False))
