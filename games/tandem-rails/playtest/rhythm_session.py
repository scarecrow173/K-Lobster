"""One shared music clock, two public lanes and one policy choice per eight bars."""
import os
from pathlib import Path

from play_pipe import run_driver

ROOT = Path(__file__).parent
ROLES = ("Front", "Rear")
DRIVER = ["lune", "run", str(ROOT / "rhythmDriver.luau")]
STYLES = {
    "novice-child": "初見。カウントを見直し、金色の記号にも挑戦したい。",
    "novice-adult": "初見。入力記号を確認し、二人のタイミングを合わせたい。",
    "regular-child": "拍を刻み続けて連続成功を伸ばしたい。難しい符号も試す。",
    "regular-adult": "通常の拍を保ち、相棒の苦戦に応じて連携に集中する。",
    "expert-child": "高得点を狙い、連携と難しい切り替えに挑戦する。",
    "expert-adult": "得点効率と相棒の調子を見て連携への集中を調整する。",
}
FOCUS = {
    "Steady": "Attempt every visible symbol with steady timing.",
    "Link": "Concentrate on gold cooperation symbols, sacrificing some ordinary taps.",
    "Wait": "Rest this passage. Do not start new notes.",
}
RULES = ("Play a two-lane rhythm chart. Front is the upper lane, Rear the lower. "
         "The white line is at x=0.2. Symbols move left. Gold symbols cooperate. "
         "Score both individual accuracy and shared links. Select attention for the next passage. "
         "A local motor handles timing. You only see the current screen data. "
         "Never claim to have heard the audio or measured human enjoyment.")


def request(role, frame):
    """Pass only rendered glyphs and HUD fields, never the generated chart or input record."""
    lane = frame["lanes"][role]
    # Empty Luau arrays can serialize as objects in Studio.
    notes = [dict(key=v["key"], gold=v["gold"], x=round(v["x"], 2)) for v in lane]
    partner = frame["lanes"]["Rear" if role == "Front" else "Front"]
    view = dict(mode=frame["mode"], elapsed=round(frame["elapsed"], 3),
                score=frame["score"], links=frame["links"], energy=frame["energy"],
                symbols=notes, partnerGold=sum(v["gold"] for v in partner))
    return dict(role=role, event="rhythmFocus", view=view, actions=list(FOCUS), criteria=FOCUS,
                question="Which focus fits your goal for the next eight bars? " +
                         " ".join(f"{k}: {v}" for k, v in FOCUS.items()),
                budget=2.4, replan=frame["elapsed"] >= 12.8)


def note(trial, role, events, clear, score):
    decisions = [e for e in events if e["kind"] == "decisionInput"]
    inputs = next(e["value"] for e in events if e["kind"] == "inputCount")
    return dict(source="event-log", trialId=trial["id"], role=role, persona=trial["team"][role],
                observation=f"曲終了時の合計は{score:,}点。方針選択{len(decisions)}回、押下と解放を合わせて{inputs}回。",
                suggestion="区間ごとの方針と、各席の判定・連携成立数を照合する。",
                evidenceSeconds=[e["at"] for e in decisions[:1]])


class Exchange:
    rules = RULES
    note = staticmethod(note)
    profile_group = "rhythm"
    sources = (Path(__file__), ROOT / "rhythmDriver.luau")
    game_sources = [f"../src/shared/{file.name}" for file in sorted((ROOT.parent / "src/shared").glob("Rhythm*.luau"))]

    def __init__(self, args):
        self.session = args.session_config
        self.studio = self.session.runtime == "studio"
        self.driver = "rhythm-" + self.session.runtime
        self.seat_rules = {role: f"{RULES} You play {role}." for role in ROLES}
        self.clients = args.clients
        self.poll = args.poll_interval
        if args.split_decisions or args.intent_memory or args.persona_choice or os.getenv("KL_MANUAL"):
            raise ValueError("use the rhythm focus rules without course routing or a course manual")
        if args.encoding not in (None, "raw") or args.scenario or args.studio_server:
            raise ValueError("rhythm uses raw shared-lane data without a separate Studio server or scenario")
        if self.session.observation == "visual" or any(s.perception.mode != "data" for s in self.session.seats.values()):
            raise ValueError("rhythm requires data observation")
        if self.studio:
            raise ValueError("rhythm driver requires Lune")
        if not self.studio and self.clients:
            raise ValueError("Lune does not use Studio clients")

    def validate(self, trial):
        if set(trial["controllers"]) != set(ROLES):
            raise ValueError("rhythm requires Front and Rear only")
        for role, controller in trial["controllers"].items():
            if controller == "agent":
                profile = trial["players"][role]
                trial["players"][role] = dict(reaction=profile["reaction"], style=STYLES[trial["team"][role]])
        if "recording" in trial:
            status = run_driver(DRIVER, None, initial=dict(self.payload(trial), validateOnly=True))
            if not status.get("valid"):
                raise ValueError(status["error"])

    @staticmethod
    def payload(trial):
        payload = dict(variant=trial["variant"], controllers=trial["controllers"], offset=trial["offset"],
                       players={role: dict(reaction=trial["players"][role]["reaction"] + trial["offset"])
                                for role in ROLES if trial["controllers"][role] == "agent"})
        if "recording" in trial:
            payload["recording"] = trial["recording"]
        return payload

    def __call__(self, driver, trial, act):
        events = []

        def decide(message):
            role, frame = message["role"], message["view"]
            if not events and self.session.clock == "realtime":
                act(dict(event="clock-sync", elapsed=frame["elapsed"]))
            turn = request(role, frame)
            action = act(turn)
            if action not in FOCUS:
                raise ValueError(f"invalid rhythm focus: {action}")
            events.append(dict(role=role, at=turn["view"]["elapsed"], kind="decisionInput", value=action))
            return action

        payload = self.payload(trial)
        result = run_driver(DRIVER, decide, initial=payload)
        if result.get("mode") != trial["variant"]:
            raise ValueError("rhythm session returned the wrong chart")
        inputs = result["acceptedInputs"] or []
        result["acceptedInputs"] = inputs
        for role in ROLES:
            count = sum(row["seat"] == role for row in inputs)
            events.append(dict(kind="inputCount", role=role, at=result["elapsed"], value=count))
        result["events"] = events
        result["id"] = trial["id"]
        return result
