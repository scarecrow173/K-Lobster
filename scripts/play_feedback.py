"""Build seat-specific observations from recorded events, separately from Worker prose."""
import json
from collections import Counter


def basic_note(trial, role, events, clear, score):
    decisions = [e for e in events if e['role']==role and e['kind']=='decisionInput']
    inputs = [e for e in events if e['role']==role and e['kind']=='input']
    return dict(source='event-log',trialId=trial['id'],role=role,persona=trial['team'][role],
                observation=f"{'成功' if clear else '失敗'}、{score}点。選択{len(decisions)}回、実入力{len(inputs)}回。",
                suggestion='選択と実入力、その後の結果を照合する。',
                evidenceSeconds=[e['at'] for e in decisions[:1]])


def auto_note(trial, role, events, clear, score):
    inputs = Counter(e["value"] for e in events if e["kind"] == "input")
    choices = Counter(e["value"] for e in events if e["kind"] == "choice")
    missed = [e for e in events if e["kind"] == "no-longer-visible"]
    returns = [e for e in events if e["kind"] == "returnCue"]
    reads = [e for e in events if e["kind"] == "read"]
    damage = [e for e in events if e["kind"] in ("damage", "row", "attack", "return") and e["value"] > 0]
    heals = [e for e in events if e["kind"] == "heal"]
    moves = [e for e in events if e["kind"] == "input" and e["value"] in ("Left", "Right")]
    evidence = []
    observation = [f"チームは{'完走' if clear else '失敗'}、{score:,}点。"]
    courses = [e for e in events if e["kind"] == "course"]
    levels = [e["value"] for e in events if e["kind"] == "level"]
    if courses:
        names = {"Risk": "挑戦側", "Steady": "中央の選択肢", "Recover": "安全側"}
        path = " → ".join(f"{names.get(e['value'], e['value'])} (Lv.{level})" for e, level in zip(courses, levels))
        observation.append(f"確定した区間は{path}。")
        preferences = [e["value"] for e in events if e["kind"] == "partnerVote"]
        matching = sum(pref == e["value"] for pref, e in zip(preferences, courses))
        if len(preferences) == len(courses) and all(preferences):
            observation.append(f"後席の希望と一致したのは{len(courses)}区間中{matching}区間。")
        evidence.extend(courses)
    if inputs["PingLeft"] + inputs["PingCenter"] + inputs["PingRight"]:
        observation.append(f"進路を合図したのは{sum(inputs[k] for k in ('PingLeft', 'PingCenter', 'PingRight'))}回。"
                           f"ジャンプ{inputs['Jump']}回、ガード{inputs['Guard']}回。")
    elif moves or inputs["PingJump"] or inputs["PingGuard"]:
        observation.append(f"左に{inputs['Left']}回、右に{inputs['Right']}回入力し、"
                           f"攻撃の合図を{inputs['PingJump'] + inputs['PingGuard']}回送った。")
    else:
        observation.append(f"合図の読み取りは{len(reads)}回、操作は{sum(inputs.values())}回。")
    if choices:
        observation.append(f"分岐では中央を{choices['safe']}回、高得点を{choices['bonus']}回、回復を{choices['heal']}回選んだ。")
    if damage or heals:
        observation.append(f"チームの被弾は{sum(e['value'] for e in damage)}回、回復は{sum(e['value'] for e in heals)}回。")
        evidence.extend(damage[:1] + heals[:1])
    if missed:
        observation.append(f"{missed[0]['at']:.2f}秒に「{missed[0]['value']}」を再確認できず、入力を見送った。")
        suggestion = "合図を出してから入力するまで、必要な表示が残るか確認する。"
        evidence.append(missed[0])
    elif returns:
        tightest = min(returns, key=lambda e: e["value"])
        observation.append(f"中央に戻る合図を出した時点で、残り時間は最短{tightest['value']:.2f}秒だった。")
        suggestion = "後席が合図を読んで中央に戻るまでの時間と、残り時間を比べる。"
        evidence.append(tightest)
    elif moves:
        double = [b for a, b in zip(moves, moves[1:]) if a["at"] == b["at"] and a["value"] == b["value"]]
        if double:
            observation.append(f"{double[0]['at']:.2f}秒に同じ方向へ続けて2回入力した。")
            suggestion = "実際に2回タップする場合も、次の判定までに移動できるか確認する。"
            evidence.append(double[0])
        else:
            suggestion = "進路の合図から最初の移動入力までの時間を確認する。"
            evidence.append(moves[0])
    elif reads:
        evidence.append(reads[0])
        suggestion = "合図の直後に別の操作が重なっていないか確認する。"
    else:
        suggestion = "最初の入力とラウンドの結果を照合する。"
    return dict(source="event-log", trialId=trial["id"], role=role, persona=trial["team"][role],
                observation="".join(observation), suggestion=suggestion,
                evidenceSeconds=sorted({e["at"] for e in evidence or events[:1]}))


def export_notes(out, automatic, worker):
    lines = [f"# {out.name}｜試行別の感想", "",
             f"ログからの自動所見 {len(automatic)}件、Workerの原文 {len(worker)}件。",
             "自動所見はプレイ記録の要約です。本人の発言や人間の評価ではありません。", ""]
    for key, note in sorted(automatic.items(), key=lambda item: (item[1]["persona"], item[0])):
        lines.extend([f"## {note['persona']} · {note['role']} · {note['trialId']}", ""])
        if key in worker:
            original = worker[key]
            lines.extend(["### Workerの原文", "", original["observation"], "", original["suggestion"], ""])
        seconds = "、".join(f"{at:.2f}" for at in note["evidenceSeconds"])
        lines.extend(["### ログからの自動所見", "", note["observation"], "",
                      f"確認したい点：{note['suggestion']}", "", f"記録時刻（秒）：{seconds or '該当なし'}", ""])
    data = dict(automaticFeedback=automatic, feedback=worker)
    for name, text in (("feedback.json", json.dumps(data, ensure_ascii=False, indent=2)),
                       ("feedback.md", "\n".join(lines))):
        target = out / name
        temp = target.with_suffix(target.suffix + ".tmp")
        temp.write_text(text, encoding="utf-8")
        temp.replace(target)


def replay_notes(out, rows, note=auto_note):
    automatic = {}
    for trial, result in rows:
        for role in trial["team"]:
            events = [e for e in result["events"] if e["role"] in (role, "team")]
            automatic[f"{trial['id']}/{role}"] = note(trial, role, events, result["clear"], result["score"])
    export_notes(out, automatic, {})
