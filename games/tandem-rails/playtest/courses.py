# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""mise exec -- uv run games/tandem-rails/playtest/courses.py RUN"""
import argparse
from collections import Counter
from pathlib import Path

from compare import load, summarize, write
from playtest import plan, replay


def check_courses(out, trials, mode, strategy):
    counts = Counter()
    for trial in trials:
        row = load(out / (trial["id"] + ".json"))
        level = 3
        for role in ("Front", "Rear"):
            events = [e for e in row["events"] if e["role"] == role]
            path = [e["value"] for e in events if e["kind"] == "course"]
            levels = [e["value"] for e in events if e["kind"] == "level"]
            if role == "Front":
                chosen = [e["value"][6:] for e in events if e["kind"] == "input" and e["value"].startswith("Choose")]
                seen = [e["value"] for e in events if e["kind"] == "partnerVote"]
                if chosen != path or (strategy and any(c != strategy for c in path)):
                    raise ValueError(f"Selection did not lock: {out}/{trial['id']}")
                front_path = path
                expected = []
                for choice in path:
                    step = {"Risk": 1, "Steady": 0, "Recover": -1}[choice]
                    level = 3 + 2 * step if mode == "Purpose" else min(5, max(1, level + step))
                    expected.append(level)
                    counts[choice] += 1
            else:
                votes = [e["value"][6:] for e in events if e["kind"] == "input" and e["value"].startswith("Prefer")]
                if votes != seen or len(votes) != len(path):
                    raise ValueError(f"Missing vote: {trial['id']}")
                counts["matched"] += sum(a == b for a, b in zip(votes, path))
            if path != front_path or levels != expected or (row["clear"] and len(path) != 3):
                raise ValueError(f"Inconsistent route: {out}/{trial['id']}")
    return counts


def run(root):
    folder = Path("games/tandem-rails/playtest")
    config = load(folder / "config.json")
    report = {}
    lines = ["# 3案の比較（Lune）", "", "各案で同じ36組と反応時間3条件を使用。固定試験では前席の決定だけを変更。",
             "希望一致は後席が希望した進路を選んだ回数。所見はログに基づく自動生成。", "",
             "| 案・作戦 | 完走 | 平均点 | 被弾 | 回復 | 挑戦 / 維持 / 立て直し | 希望一致 |",
             "|---|---:|---:|---:|---:|---:|---:|"]
    for mode in ("Purpose", "Difficulty", "Hybrid"):
        for strategy in (None, "Risk", "Steady", "Recover"):
            name = f"{mode}-{strategy or 'Adaptive'}"
            out = root / name
            out.mkdir(parents=True, exist_ok=True)
            trials = list(plan(folder, config, mode))
            if strategy:
                for trial in trials:
                    trial["players"]["Front"] = dict(trial["players"]["Front"], courseStrategy=strategy)
            replay(folder, config, trials, out, None)
            totals, _ = summarize(out, trials)
            choices = check_courses(out, trials, mode, strategy)
            report[name] = dict(totals, **choices)
            decisions = [choices[k] for k in ("Risk", "Steady", "Recover")]
            lines.append(f"| [{name}]({name}/feedback.md) | {totals['clears']}/{len(trials)} | "
                         f"{totals['meanScore']:.1f} | {totals['hits']} | {totals['heals']} | "
                         f"{' / '.join(map(str, decisions))} | {choices['matched']}/{sum(decisions)} |")
    write(root / "evaluation.json", report)
    (root / "comparison.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run")
    args = parser.parse_args()
    if not args.run.replace("-", "").replace("_", "").isalnum():
        parser.error("use a simple run name")
    run(Path("captures/playtest/tandem-rails") / args.run)
