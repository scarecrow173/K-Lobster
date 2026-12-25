"""One shared music clock, two public lanes and one policy choice per eight bars."""
import asyncio
import json
import os
import secrets
import time
import uuid
from pathlib import Path

from play_pipe import run_driver
from play_session import validate_inputs
from play_studio import connect
from play_studio_agent import OBSERVE_CODE

ROOT = Path(__file__).parent
ROLES = ("Front", "Rear")
SECTION_BEATS = 32
RIDES = {"G-1X": "g1", "G-2X": "g2"}
RIDE_RULES = {
    "G-1X": "Two cars: Front drives red (1), Rear blue (2). A rocker on your side launches your partner. "
            "Jump low if they miss. Diving early while airborne can strike a spool.",
    "G-2X": "One car: Front steers on the ground, Rear jumps. Choose a lane before takeoff. "
            "Charge on the spring to clear the fence straight ahead. A low hop can use the other lane "
            "or turn to the arch after landing. The car cannot steer in the air.",
}
RIDE_FOCUS = {
    "Steady": "Take the low route and jump independently. Avoid starting a launch.",
    "Link": "Use the spring with your partner to collect high cheese. Recover low if needed.",
    "Wait": "Rest this passage. Do not start new actions.",
}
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


def beat_position(frame):
    if "beat" in frame:
        return frame["beat"]
    if frame.get("song"):
        raise ValueError("a variable-tempo run requires beat information")
    return frame["elapsed"] / 0.4  # legacy Studio response


def request(role, frame):
    """Pass only the visible playfield and HUD, never the course plan or input record."""
    if frame["mode"] in RIDES:
        view = {k: frame[k] for k in ("mode", "song", "beat", "elapsed", "bpm", "cheese", "bumps")}
        fields = ("x", "height", "boosted", "charging", "braced")
        if frame["mode"] == "G-2X":
            fields += ("airborne",)
        view["cars"] = [{k: car[k] for k in fields} for car in frame["cars"]]
        view["obstacles"] = [{k: prop[k] for k in ("kind", "distance", "side", "lane")}
                             for prop in frame["obstacles"]]
        return dict(role=role, event="rhythmFocus", view=view, actions=list(RIDE_FOCUS),
                    criteria=RIDE_FOCUS, budget=2.4, replan=beat_position(frame) >= SECTION_BEATS,
                    question="How will you approach the next eight bars? " +
                             " ".join(f"{k}: {v}" for k, v in RIDE_FOCUS.items()))
    lane = frame["lanes"][role]
    # Empty Luau arrays can serialize as objects in Studio.
    notes = [dict(key=v["key"], gold=v["gold"], x=round(v["x"], 2)) for v in lane]
    partner = frame["lanes"]["Rear" if role == "Front" else "Front"]
    view = dict(mode=frame["mode"], elapsed=round(frame["elapsed"], 3),
                score=frame["score"], links=frame["links"], energy=frame["energy"],
                symbols=notes, partnerGold=sum(v["gold"] for v in partner))
    if frame.get("song"):
        for key in ("playing", "layers"):
            if key in frame:
                view[key] = frame[key]
        view.update(song=frame["song"], beat=round(frame["beat"], 3), bpm=frame["bpm"])
    return dict(role=role, event="rhythmFocus", view=view, actions=list(FOCUS), criteria=FOCUS,
                question="Which focus fits your goal for the next eight bars? " +
                         " ".join(f"{k}: {v}" for k, v in FOCUS.items()),
                budget=2.4, replan=beat_position(frame) >= SECTION_BEATS)


def note(trial, role, events, clear, score):
    decisions = [e for e in events if e["kind"] == "decisionInput"]
    inputs = next(e["value"] for e in events if e["kind"] == "inputCount")
    return dict(source="event-log", trialId=trial["id"], role=role, persona=trial["team"][role],
                observation=f"曲終了時の合計は{score:,}点。方針選択{len(decisions)}回、押下と解放を合わせて{inputs}回。",
                suggestion="区間ごとの方針と、各席の判定・連携成立数を照合する。",
                evidenceSeconds=[e["at"] for e in decisions[:1]])


def prepare_program(args, trial):
    """Resolve shuffled choices once, before the shared journal compares contexts."""
    mode = trial["variant"]
    song = getattr(args, "rhythm_song", None)
    path = args.session_config.recording
    original = {}
    if path:
        record = json.loads(Path(path).read_text(encoding="utf-8"))
        if isinstance(record, dict) and isinstance(record.get("context"), dict):
            original = record["context"]
    if mode in RIDES and not song:
        song = original.get("song", RIDES[mode])
    context = {}
    if mode == "G-2" and (not path or "steering" in original):
        context["steering"] = "dpad"
    options = {}
    for key in ("route", "seed", "mix"):
        value = getattr(args, "rhythm_" + key, None)
        if value is None and song:
            value = original.get(key)
        if value is not None:
            options[key] = value
    if options and not song:
        raise ValueError("route, seed and mix require --rhythm-song")
    if song:
        if song not in ("common", {"G-1": "g1", "G-2": "g2", **RIDES}[mode]):
            raise ValueError("--rhythm-song must match the variant or be common")
        context["song"] = song
        if options.get("route", "continue") not in ("continue", "boss", "cupboard", "shuffle"):
            raise ValueError("invalid rhythm route")
        if options.get("mix", "adaptive") not in ("adaptive", "full"):
            raise ValueError("invalid rhythm mix")
        if options.get("route") == "shuffle" and "seed" not in options:
            options["seed"] = secrets.randbelow(2147483646) + 1
        if "seed" in options and (type(options["seed"]) is not int or not 1 <= options["seed"] <= 2147483646):
            raise ValueError("--rhythm-seed must be an integer in 1..2147483646")
    plan = run_driver(DRIVER, None, initial={**context, **options, "variant": mode, "planOnly": True})
    if "error" in plan:
        raise ValueError(plan["error"])
    # Omit default fields so earlier song-only and pre-D-pad journals still match.
    if song:
        if plan.get("chart") and (mode in RIDES or not path or "chart" in original):
            context["chart"] = plan["chart"]
        if plan["route"] != "continue":
            context["route"] = plan["route"]
        if options.get("mix") == "full":
            context["mix"] = "full"
        if "seed" in options:
            context["seed"] = options["seed"]
    if context:
        trial["recordingContext"] = context
    return plan


class Exchange:
    rules = RULES
    note = staticmethod(note)
    profile_group = "rhythm"
    sources = (Path(__file__), ROOT / "rhythmDriver.luau")
    game_sources = [f"../src/shared/{file.name}" for file in sorted((ROOT.parent / "src/shared").glob("Rhythm*.luau"))]

    def __init__(self, args, trial):
        self.session = args.session_config
        self.studio = self.session.runtime == "studio"
        self.view = getattr(args, "rhythm_view", None)
        if self.view and not self.studio:
            raise ValueError("--rhythm-view requires Studio")
        self.wait_for_pad = getattr(args, "wait_for_pad", False)
        if self.wait_for_pad and (not self.studio or "human" not in self.session.controllers.values()):
            raise ValueError("--wait-for-pad requires a human seat in Studio")
        self.driver = "rhythm-" + self.session.runtime
        if trial["variant"] in RIDES:
            if self.view == "2d":
                raise ValueError("G-1X and G-2X use the 3D track")
            self.rules = (RIDE_RULES[trial["variant"]] + " Distances are beats ahead. Lane -1 is left, +1 is right. "
                          "Clear obstacles and collect cheese. Your motor reacts to visible terrain. "
                          "Do not claim to have heard audio or measured enjoyment.")
        self.seat_rules = {role: f"{self.rules} You play {role}." for role in ROLES}
        self.clients = args.clients
        self.poll = args.poll_interval
        if args.split_decisions or args.intent_memory or args.persona_choice or os.getenv("KL_MANUAL"):
            raise ValueError("use the rhythm focus rules without course routing or a course manual")
        if args.encoding not in (None, "raw") or args.scenario or args.studio_server:
            raise ValueError("rhythm uses raw shared-lane data without a separate Studio server or scenario")
        if self.session.observation == "visual" or any(s.perception.mode != "data" for s in self.session.seats.values()):
            raise ValueError("rhythm requires data observation")
        if self.studio:
            if len(self.clients) != 1:
                raise ValueError("rhythm uses one shared Studio client, pass --clients STUDIO_ID")
            if any(s.host not in ("studio-client", "external") for s in self.session.seats.values()):
                raise ValueError("use the shared Studio client for controls (CPU requires host studio-client)")
            self.game_sources = self.game_sources + [
                "../" + file.relative_to(ROOT.parent).as_posix()
                for pattern in ("client/Rhythm*.luau", "client/RhythmRide/*.luau")
                for file in sorted((ROOT.parent / "src").glob(pattern))
            ]
        if not self.studio and self.clients:
            raise ValueError("Lune does not use Studio clients")

        self.plan = prepare_program(args, trial)

    def validate(self, trial):
        if set(trial["controllers"]) != set(ROLES):
            raise ValueError("rhythm requires Front and Rear only")
        if trial["variant"] == "G-2" and trial["controllers"]["Front"] != "recorded":
            # A replacement Front uses today's controls even if Rear is from an old run.
            trial.setdefault("recordingContext", {})["steering"] = "dpad"
        for role, controller in trial["controllers"].items():
            if controller == "agent":
                profile = trial["players"][role]
                style = profile.get("style", "") if trial["variant"] in RIDES else STYLES[trial["team"][role]]
                trial["players"][role] = dict(reaction=profile["reaction"], style=style)
        if self.studio:
            trial["presentation"] = self.view or "3d"
        if "recording" in trial:
            status = run_driver(DRIVER, None, initial=dict(self.payload(trial), validateOnly=True))
            if not status.get("valid"):
                raise ValueError(status["error"])

    @staticmethod
    def payload(trial):
        payload = dict(variant=trial["variant"], controllers=trial["controllers"], offset=trial["offset"],
                       players={role: dict(reaction=trial["players"][role]["reaction"] + trial["offset"])
                                for role in ROLES if trial["controllers"][role] == "agent"})
        context = trial.get("recordingContext", {})
        for key in ("song", "route", "mix", "seed"):
            if key in context:
                payload[key] = context[key]
        if trial["variant"] == "G-2" and trial["controllers"]["Front"] == "recorded" and "steering" not in context:
            payload["legacyChord"] = True
        if (trial["variant"] == "G-1" and context.get("song") == "g1" and "chart" not in context
                and "recorded" in trial["controllers"].values()):
            payload["legacyPattern"] = True
        if "presentation" in trial:
            payload["presentation"] = trial["presentation"]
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
        if self.studio:
            agents = [r for r in ROLES if trial["controllers"][r] == "agent"]
            result = asyncio.run(self.play_studio(payload, agents, decide))
            if result.get("presentation") != payload["presentation"]:
                raise ValueError("wrong rhythm view returned by Studio, check the build and Rojo connection")
        else:
            result = run_driver(DRIVER, decide, initial=payload)
            # Lune serializes an empty Luau table as an object even for an empty array.
            if result.get("acceptedInputs") == {}:
                result["acceptedInputs"] = []
        if result.get("song") != payload.get("song"):
            raise ValueError("rhythm session returned the wrong song")
        if payload.get("song") and (result.get("route") != self.plan["route"]
                                    or result.get("courseLayout") != self.plan["layout"]
                                    or result.get("mix") != payload.get("mix", "adaptive")
                                    or abs(result["elapsed"] - self.plan["duration"]) > 1e-6):
            raise ValueError("rhythm session returned the wrong program, check the build and Rojo connection")
        if (result.get("mode") != trial["variant"]
                or result.get("chart") != trial.get("recordingContext", {}).get("chart")):
            raise ValueError("rhythm session returned the wrong chart")
        inputs = validate_inputs(result["acceptedInputs"], ROLES)
        for role in ROLES:
            count = sum(row["seat"] == role for row in inputs)
            events.append(dict(kind="inputCount", role=role, at=result["elapsed"], value=count))
        result["events"] = events
        result["id"] = trial["id"]
        return result

    async def play_studio(self, trial, agents, decide):
        timeout = self.plan["duration"] + 50
        passages = (self.plan["beats"] + SECTION_BEATS - 1) // SECTION_BEATS
        token = uuid.uuid4().hex
        async with connect() as call:
            async def execute(code):
                raw = await call("execute_luau", studio_id=self.clients[0], datamodel_type="Client", code=code)
                try:
                    return json.loads(raw)
                except json.JSONDecodeError as exc:
                    raise RuntimeError(f"rhythm Studio reply was not JSON: {raw[:200]}") from exc

            async def invoke(op, data=None):
                text = json.dumps(data, separators=(",", ":"), allow_nan=False)
                code = ('local h=game:GetService("HttpService") local r=game.ReplicatedStorage '
                        f'local data=h:JSONDecode({json.dumps(text)}) ')
                if op == "focus":
                    code += (f'data.id="{token}" '
                             'return h:JSONEncode(r.__K_LOBSTER_AGENT:Invoke("dispatch","RhythmFocus",data))')
                else:
                    code += ('local port=r:FindFirstChild("RhythmSession") '
                             'assert(port,"Open a current Tandem Rails build and enter Play") '
                             f'return h:JSONEncode(port:Invoke("{op}","{token}",data))')
                return await execute(code)

            if not await invoke("arm" if self.wait_for_pad else "start", trial):
                raise RuntimeError("return to the mode menu on the shared Studio client")
            try:
                deadline = time.monotonic() + timeout
                section = 0
                while time.monotonic() < deadline:
                    state = await invoke("result")
                    if not isinstance(state, dict) or state.get("error"):
                        raise RuntimeError(f"rhythm interrupted: {state}")
                    if state.get("status") == "WaitingForPad":
                        deadline = time.monotonic() + timeout
                        await asyncio.sleep(0.5)
                        continue
                    if state.get("result"):
                        if agents and section != passages:
                            raise RuntimeError(f"received {section} of {passages} rhythm decisions per agent")
                        result, count = state["result"], state["count"]
                        rows = []
                        while len(rows) < count:
                            page = await invoke("inputs", len(rows) + 1)
                            if not isinstance(page, list) or not page or len(rows) + len(page) > count:
                                raise RuntimeError("incomplete or invalid rhythm journal")
                            rows.extend(page)
                        result["acceptedInputs"] = rows
                        return result
                    delay = 1.0
                    if agents and section < passages:
                        frame = (await execute(OBSERVE_CODE)).get("states", {}).get("rhythm", {})
                        delay = self.poll
                        if frame.get("mode") == trial["variant"]:
                            if frame.get("song") != trial.get("song"):
                                raise RuntimeError("observed an unexpected song in Studio")
                            beat = beat_position(frame)
                            if beat + 1e-7 >= section * SECTION_BEATS:
                                for role in agents:
                                    action = await asyncio.to_thread(decide, dict(role=role, view=frame))
                                    if not await invoke("focus", dict(role=role, action=action)):
                                        raise RuntimeError("rhythm focus was not accepted")
                                section += 1
                            beats_left = section * SECTION_BEATS - beat
                            delay = max(self.poll, min(1., beats_left * 60 / frame.get("bpm", 150) - .12))
                    await asyncio.sleep(delay)
                raise TimeoutError("rhythm session did not finish")
            except BaseException:
                await invoke("cancel")
                raise
