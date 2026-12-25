"""Compare G-1/G-2 agents or verify a same-chart replay. Run names select the first round only."""
import argparse
import json
import math
from pathlib import Path

ROOT = Path("captures/playtest/tandem-rails")
AUDIO = {"audioScheduled", "audioDeferred", "audioMaxDeferralMs", "dropped"}
RIDES = {"G-1X": "g1", "G-2X": "g2"}


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def trial_path(path, kinds=("agent",)):
    if not path.exists() and path.name == str(path):
        path = ROOT / path
    if (path / "result.json").is_file():
        return path
    trials = [f for kind in kinds for f in (path / kind).glob("*/result.json")]
    if len(trials) != 1:
        raise ValueError(f"{path}: specify a single rhythm trial directory")
    return trials[0].parent


def program_context(result):
    song = result.get("song")
    context = {"song": song} if song else {}
    if result["mode"] in RIDES:
        revisions = {"workshop-v1", "workshop-v2"}
        if result["mode"] == "G-2X":
            revisions.add("workshop-v3")
        if result.get("chart") not in revisions or song not in ("common", RIDES[result["mode"]]):
            raise ValueError("unknown action course or song")
        context["chart"] = result["chart"]
    elif "chart" in result:
        if result.get("mode") != "G-1" or song != "g1" or result["chart"] != "spool-v1":
            raise ValueError("unknown rhythm chart")
        context["chart"] = result["chart"]
    # Legacy exercises and pre-arrangement captures have no program fields.
    if not any(key in result for key in ("route", "mix", "legs", "arrangement", "courseLayout")):
        return context
    route, mix = result.get("route"), result.get("mix")
    if not song or route not in ("continue", "boss", "cupboard") or mix not in ("adaptive", "full"):
        raise ValueError("incomplete rhythm program")
    layout = result.get("courseLayout")
    if not isinstance(layout, dict) or layout.get("version") != 1:
        raise ValueError("unknown course layout")
    if "seed" in layout:
        context["seed"] = layout["seed"]
    if route != "continue":
        context["route"] = route
    if mix != "adaptive":
        context["mix"] = mix
    legs = result.get("legs", [])
    if [leg["song"] for leg in legs] != ([song] if route == "continue" else [song, route, song]):
        raise ValueError("music legs disagree with the route")
    events = result.get("arrangement", [])
    if [event["bar"] for event in events] != list(range(1, 57 if route == "continue" else 89, 4)):
        raise ValueError("incomplete arrangement history")
    return context


def replay_data(folder, *, replay):
    session = read(folder / "session.json")
    result = read(folder / "result.json")
    journal = read(folder / "inputs.json")
    mode = result["mode"]
    if mode not in ("G-1", "G-2", *RIDES) or journal["variant"] != mode or result["clear"] is not True:
        raise ValueError(f"{folder}: expected a complete rhythm session and its input record")
    song = result.get("song")
    context = program_context(result)
    if "steering" in result:
        if mode != "G-2" or result["steering"] != "dpad":
            raise ValueError(f"{folder}: unknown steering scheme")
        context["steering"] = result["steering"]
    if journal.get("context") != (context or None):
        raise ValueError(f"{folder}: input context disagrees with the selected program or steering")
    controllers = {k: v["controller"] for k, v in session["seats"].items()}
    if replay and (controllers != {"Front": "recorded", "Rear": "recorded"} or not session.get("recording")):
        raise ValueError(f"{folder}: both replay seats must be recorded")
    rows = journal["inputs"]
    if not isinstance(rows, list) or any(not isinstance(r, dict) or set(r) != {"at", "seat", "action"} for r in rows):
        raise ValueError(f"{folder}: expected a list of timed seat actions")
    counts = {e["role"]: e["value"] for e in result["events"] if e["kind"] == "inputCount"}
    if (counts != {r: sum(row["seat"] == r for row in rows) for r in ("Front", "Rear")}
            or sum(counts.values()) != len(rows)):
        raise ValueError(f"{folder}: input counts disagree with the result")
    metrics = {k: v for k, v in result.items() if type(v) in (int, float, bool)}
    required = {"score", "maxScore", "scoreRate", "elapsed"}
    if mode in RIDES:
        required.update(("passed", "bumps", "launched", "cheese", "lowSaves", "underpasses", "softLandings"))
        if not isinstance(result.get("contacts"), list) or len(result["contacts"]) != result["passed"] + result["bumps"]:
            raise ValueError("missing action contact history")
    else:
        required.update(("FrontNotes", "RearNotes"))
    if not required <= metrics.keys():
        raise ValueError(f"{folder}: incomplete game metrics")
    if "metrics" in session["observers"] and read(folder / "metrics.json") != metrics:
        raise ValueError(f"{folder}: metrics.json disagrees with result.json")
    chart = f"{mode}/{song}" if song else mode
    if "steering" in context:
        chart += "/dpad"
    for key in ("chart", "route", "mix", "seed"):
        if key in context:
            chart += "/" + str(context[key])
    timeline = {k: result[k] for k in ("courseLayout", "legs", "arrangement", "contacts") if k in result}
    return chart, rows, {k: v for k, v in metrics.items() if k not in AUDIO}, timeline


def verify_replay(first, second):
    original, replay = [trial_path(p, ("agent", "session")) for p in (first, second)]
    if original.samefile(replay):
        raise ValueError("supply two distinct runs")
    mode, inputs, metrics, timeline = replay_data(original, replay=False)
    other, rows, actual, replay_timeline = replay_data(replay, replay=True)
    if mode != other:
        raise ValueError(f"chart mismatch: {mode} vs {other}")
    if len(inputs) != len(rows):
        raise ValueError(f"input count: {len(inputs)} vs {len(rows)}")
    for index, (a, b) in enumerate(zip(inputs, rows), 1):
        if a != b:
            raise ValueError(f"input {index}: {a} vs {b}")
    for key in sorted(metrics.keys() | actual.keys()):
        if metrics.get(key) != actual.get(key):
            raise ValueError(f"metric {key}: {metrics.get(key)} vs {actual.get(key)}")
    for key, expected in timeline.items():
        if replay_timeline.get(key) != expected:
            raise ValueError(f"rhythm timeline mismatch: {key}")
    matched = "・経路・編成履歴" if timeline else ""
    if "contacts" in timeline:
        matched += "・通過と衝突の順序"
    return f"{mode}  入力 {len(rows)} 件・ゲーム指標 {len(metrics)} 項目{matched}が一致。音声予約は照合対象外。"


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
    # D-pad steering is intrinsic to G-2, like the chart variant. Keep the
    # selected song and all other conditions in the cross-variant comparison.
    context = trial.get("recordingContext", {})
    if "steering" in context or "steering" in result:
        if mode != "G-2" or context.get("steering") != "dpad" or result.get("steering") != "dpad":
            raise ValueError(f"{folder}: inconsistent steering scheme")
        del context["steering"]
        if not context:
            del trial["recordingContext"]
    if context != program_context(result):
        raise ValueError(f"{folder}: program does not match the recorded trial")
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
        passages = len(result["arrangement"]) // 2 if "arrangement" in result else 7
        if (len(turns) != passages or any(t["role"] != role or t["view"]["mode"] != mode for t in turns)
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
    parser.add_argument("--replay", action="store_true", help="check a recording against a full two-seat replay")
    parser.add_argument("first", type=Path)
    parser.add_argument("second", type=Path)
    args = parser.parse_args()
    try:
        if args.replay:
            print(verify_replay(args.first, args.second))
        else:
            print(render(comparison(args.first, args.second)))
    except (ValueError, KeyError, OSError, ZeroDivisionError) as exc:
        parser.error(str(exc))
