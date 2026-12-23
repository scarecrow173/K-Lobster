"""Compare matched G-1/G-2 agent trials. Run names select the first round only."""
import argparse
import json
import math
from pathlib import Path

ROOT = Path("captures/playtest/tandem-rails")


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def trial_path(path):
    if not path.exists() and path.name == str(path):
        path = ROOT / path
    if (path / "identity.json").is_file():
        return path
    trials = list((path / "agent").glob("*/identity.json"))
    if len(trials) != 1:
        raise ValueError(f"{path}: specify a single rhythm agent trial directory")
    return trials[0].parent


def load(path):
    folder = trial_path(path)
    result = read(folder / "result.json")
    manifest = read(folder / "identity.json")
    session = read(folder / "session.json")
    identity = manifest["identity"]
    trial = identity["trial"]
    mode = trial.pop("variant")
    if mode not in ("G-1", "G-2") or result["mode"] != mode or result["id"] != trial["id"]:
        raise ValueError(f"{folder}: expected a matching rhythm result")
    if identity["driver"] != "rhythm-" + session["runtime"] or not result["clear"]:
        raise ValueError(f"{folder}: need a complete rhythm session")
    if session["runtime"] == "studio" and result.get("dropped") != 0:
        raise ValueError(f"{folder}: missing audio check or rejected cues")
    if identity.get("experience", {}).get("carried"):
        raise ValueError(f"{folder}: start both trials with fresh experience")
    if any(s["controller"] == "recorded" for s in session["seats"].values()):
        raise ValueError(f"{folder}: use original controllers for a design comparison")
    if not math.isclose(result["scoreRate"], result["score"] / result["maxScore"]):
        raise ValueError(f"{folder}: score and reference maximum disagree")
    if not trial["team"] or trial["controllers"] != {r: s["controller"] for r, s in session["seats"].items()}:
        raise ValueError(f"{folder}: controller configuration does not match the trial")
    for role in trial["team"]:
        turns = [json.loads(line) for line in (folder / f"{role}.jsonl").read_text(encoding="utf-8").splitlines()]
        choices = [(e["at"], e["value"]) for e in result["events"]
                   if e["kind"] == "decisionInput" and e["role"] == role]
        if (len(turns) != 7 or any(t["role"] != role or t["view"]["mode"] != mode for t in turns)
                or choices != [(t["view"]["elapsed"], t["action"]) for t in turns]):
            raise ValueError(f"{folder}: incomplete decision trace for {role}")
        if identity["clock"] == "realtime" and any(t.get("missedDeadline") is not False for t in turns):
            raise ValueError(f"{folder}: missing or missed decision deadline for {role}")
    return mode, (session, identity, manifest["game"]), result


def comparison(first, second):
    a, conditions, left = load(first)
    b, other, right = load(second)
    if a == b or conditions != other:
        raise ValueError("supply one G-1 and one G-2 with identical seats, timing, model, protocol and game code")
    return {a: left, b: right}


def display(result):
    def group(key):
        if key + "Groups" not in result:
            return "—"
        success, total = result[key + "Success"], result[key + "Groups"]
        return f"{success} / {total} ({success / total:.1%})"

    row = {"得点 / 満点": f'{result["score"]:,} / {result["maxScore"]:,}', "得点率": f'{result["scoreRate"]:.2%}'}
    for role in ("Front", "Rear"):
        row[role + " ミス / 全ノーツ"] = f'{result[role + "Miss"]} / {result[role + "Notes"]}'
        row[role + " PERFECT / GREAT / GOOD"] = " / ".join(str(result[role + k]) for k in ("Perfect", "Great", "Good"))
        row[role + " 押下・解放 / 秒"] = f'{result[role + "EdgesPerSecond"]:.2f}'
        row[role + " 最長無入力時間"] = f'{result[role + "LongestGapMs"]} ms'
        row[role + " 個人得点率"] = f'{result[role + "Quality"]:.2%}'
        error = result.get(role + "MeanAbsMs")
        row[role + " 成功時の平均絶対誤差"] = "—" if error is None else f"{error:.2f} ms"
        hold = result.get(role + "HoldRate")
        row[role + " 長押し完遂率"] = "—" if hold is None else f"{hold:.1%}"
    for key, label in (("sync", "同時判定"), ("relay", "受け渡し"), ("interlock", "補完"), ("overlap", "重ね合わせ")):
        row[label] = group(key)
    row["同期失敗　片側以上が未成立 / 精度不足 / 打点差超過"] = " / ".join(
        str(result[k]) for k in ("syncMissing", "syncGradeMiss", "syncSpreadMiss"))
    delta = result.get("syncMeanAbsMs")
    row["同期対象での打点差"] = "—" if delta is None else f'{delta:.2f} ms ({result["syncPairs"]}組)'
    row["バースト発動回数"] = str(result["burst"])
    if "audioScheduled" in result:
        row["音の繰り越し / 予約数"] = f'{result["audioDeferred"]} / {result["audioScheduled"]}'
        row["最大繰り越し"] = f'{result["audioMaxDeferralMs"]} ms'
    return row


def render(pair):
    one, two = display(pair["G-1"]), display(pair["G-2"])
    if one.keys() != two.keys():
        raise ValueError("audio diagnostics differ between trials")
    lines = ["| 指標 | G-1 | G-2 |", "|---|---:|---:|"]
    lines.extend(f"| {label} | {value} | {two[label]} |" for label, value in one.items())
    lines.append("\n— は該当する判定または標本がない項目。打点差は両者が入力できた組だけで集計。")
    lines.append("譜面の密度と操作の難度が異なるため、得点率だけで面白さの優劣は判断できません。")
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("first", type=Path)
    parser.add_argument("second", type=Path)
    args = parser.parse_args()
    try:
        print(render(comparison(args.first, args.second)))
    except (ValueError, KeyError, OSError, ZeroDivisionError) as exc:
        parser.error(str(exc))
