"""Run real local-LLM Front/Rear/Cat seats against the Luau Round simulation.

The Python side never chooses a gameplay action. It only exposes each seat's public
view, validates the model's chosen action, and expands destination choices into the
primitive lane inputs that Round accepts.
"""
import argparse
import concurrent.futures
import collections
import json
import math
import os
import shutil
import subprocess
import sys
import time
from datetime import datetime, timezone
from http.client import HTTPConnection
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
BRIDGE = Path(__file__).with_name("llm_round_bridge.luau")
DT = 1 / 30
CAT_INTERVAL = 3.0
REACTION = {"Front": 0.22, "Rear": 0.24, "Cat": 0.20}
INPUT_GAP_TICKS = 5
LANE_NAMES = {-1: "Left", 0: "Center", 1: "Right"}
NO_LANE = 99
OPPONENTS = ["CPU", "Attacker", "Chaser", "Director", "HybridCat"]


def dump_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(path.suffix + ".tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False), encoding="utf-8")
    temp.replace(path)


def append_jsonl(fileobj, data):
    fileobj.write(json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False) + "\n")
    fileobj.flush()


def lane(value):
    return LANE_NAMES.get(int(value), str(value))


def finite(value, digits=3):
    if value is None:
        return None
    return round(float(value), digits)


class Bridge:
    def __init__(self):
        command = ["lune", "run", str(BRIDGE)]
        if shutil.which("lune") is None:
            command = ["mise", "exec", "--", *command]
        self.process = subprocess.Popen(
            command,
            cwd=ROOT,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            bufsize=1,
        )

    def call(self, **command):
        if self.process.poll() is not None:
            raise RuntimeError("lune bridge exited: " + self.process.stderr.read())
        self.process.stdin.write(json.dumps(command, separators=(",", ":")) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("lune bridge closed stdout: " + self.process.stderr.read())
        response = json.loads(line)
        if not response.get("ok"):
            raise RuntimeError(response.get("error", "unknown bridge error"))
        return response["state"]

    def close(self):
        if self.process.poll() is None:
            try:
                self.process.stdin.close()
                self.process.wait(timeout=2)
            except Exception:
                self.process.kill()
        if self.process.poll() is None:
            self.process.kill()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


class LocalLLM:
    def __init__(self, port, model="local"):
        self.port = port
        self.model = model
        self.props = self.get_props()

    def get_props(self):
        conn = HTTPConnection("127.0.0.1", self.port, timeout=10)
        try:
            conn.request("GET", "/props")
            response = conn.getresponse()
            raw = response.read()
            if response.status != 200:
                raise RuntimeError(f"local model /props HTTP {response.status}: {raw[:300]!r}")
            return json.loads(raw)
        finally:
            conn.close()

    def ask(self, system, data, actions, limit=128):
        schema = {
            "type": "object",
            "properties": {
                "assessment": {"type": "string"},
                "action": {"type": "string", "enum": list(actions)},
                "intent": {"type": "string"},
            },
            "required": ["assessment", "action", "intent"],
            "additionalProperties": False,
        }
        body = {
            "model": self.model,
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": json.dumps(data, ensure_ascii=False, separators=(",", ":"))},
            ],
            "temperature": 0,
            "max_tokens": limit,
            "chat_template_kwargs": {"enable_thinking": False},
            "response_format": {
                "type": "json_schema",
                "json_schema": {"name": "seat_decision", "strict": True, "schema": schema},
            },
        }
        started = time.monotonic()
        conn = HTTPConnection("127.0.0.1", self.port, timeout=120)
        try:
            conn.request("POST", "/v1/chat/completions", json.dumps(body), {"Content-Type": "application/json"})
            response = conn.getresponse()
            raw = response.read()
        finally:
            conn.close()
        elapsed = time.monotonic() - started
        if response.status != 200:
            raise RuntimeError(f"local inference HTTP {response.status}: {raw[:400]!r}")
        reply = json.loads(raw)
        choice = reply["choices"][0]
        if choice.get("finish_reason") != "stop":
            raise RuntimeError("local inference did not finish cleanly")
        content = choice["message"]["content"]
        answer = json.loads(content)
        if answer.get("action") not in actions or not isinstance(answer.get("intent"), str) or not isinstance(answer.get("assessment"), str):
            raise RuntimeError(f"invalid model action payload: {content!r}")
        return {
            "assessment": answer["assessment"],
            "action": answer["action"],
            "intent": answer["intent"],
            "raw": content,
            "inferenceSeconds": round(elapsed, 3),
            "usage": reply.get("usage", {}),
            "systemFingerprint": reply.get("system_fingerprint", ""),
        }


def base_view(state):
    return {
        "elapsed": finite(state["elapsed"], 2),
        "status": state["status"],
        "mode": state["mode"],
        "opponent": state["opponent"],
        "lives": state["lives"],
        "coins": state["coins"],
        "score": state["score"],
        "combo": state["combo"],
        "cartLane": state["lane"],
        "cartLanePosition": finite(state["lanePosition"]),
        "course": state["course"],
        "level": state["level"],
        "segment": state["segment"],
    }


def ping_view(ping, elapsed, duration=0.75):
    if not ping or ping.get("id", 0) <= 0 or not ping.get("text"):
        return None
    age = max(0, elapsed - ping.get("at", 0))
    if age > duration:
        return None
    return {"text": ping["text"], "age": finite(age)}


def decision_view(state):
    if not state.get("decision"):
        return None
    return {
        "index": state["decision"],
        "endsIn": finite(max(0, state["decisionEnd"] - state["elapsed"])),
        "partnerPreference": state.get("preference") or None,
        "currentSelection": state.get("selection") or None,
        "offers": state.get("offers", []),
    }


def forward_view(state):
    rows = []
    next_index = max(1, int(state.get("nextRow", 1)))
    for row in state.get("rows", [])[next_index - 1:next_index + 1]:
        visible_in = row["time"] - state["elapsed"]
        if visible_in < 0 or visible_in > (row.get("window") or 1.5):
            continue
        rows.append({
            "in": finite(visible_in),
            "safeLane": lane(row["targetLane"]),
            "coinLane": lane(row.get("coinLane", row["targetLane"])),
            "bonusLane": lane(row["bonusLane"]) if row.get("bonusLane") is not None else None,
            "recoveryLane": lane(-row["bonusLane"]) if row.get("bonusLane") is not None and state["lives"] < 5 else None,
            "blockedLanes": [lane(x) for x in row.get("blocked", [])],
            "reward": row.get("reward", 1),
            "heals": bool(row.get("heal")),
        })
    return rows


def public_view(state, seat):
    view = base_view(state)
    elapsed = state["elapsed"]
    if seat == "Front":
        view.update({
            "role": "Front",
            "forwardRows": forward_view(state),
            "returnCenterIn": finite(state["returnAt"] - elapsed) if state.get("returnAt") else None,
            "partnerWarning": ping_view(
                state["pings"]["Front"],
                elapsed,
                max(0.75, state.get("attackImpactAt", 0) - state["pings"]["Front"].get("at", 0)),
            ),
            "jumpActiveFor": finite(max(0, state.get("jumpUntil", 0) - elapsed)),
            "guardActiveFor": finite(max(0, state.get("guardUntil", 0) - elapsed)),
            "defenseCooldownFor": finite(max(0, state.get("cooldownUntil", 0) - elapsed)),
            "decision": decision_view(state),
        })
    elif seat == "Rear":
        cat = state.get("cat") or {}
        attack = None
        if state.get("attackKind") and not state.get("attackResolved", True):
            attack = {
                "kind": state["attackKind"],
                "impactIn": finite(max(0, state["attackImpactAt"] - elapsed)),
                "telegraphAge": finite(max(0, elapsed - state["attackTelegraphAt"])),
            }
        view.update({
            "role": "Rear",
            "laneSignal": ping_view(state["pings"]["Rear"], elapsed),
            "visibleCat": {
                "lane": cat.get("lane"),
                "trapLane": None if cat.get("trapLane") == NO_LANE else cat.get("trapLane"),
                "trapActiveIn": finite(max(0, cat.get("trapAt", 0) - elapsed)) if cat.get("trapLane") != NO_LANE else None,
            },
            "catAttack": attack,
            "decision": decision_view(state),
        })
    elif seat == "Cat":
        cat = state.get("cat") or {}
        attack = None
        if state.get("attackKind") and not state.get("attackResolved", True):
            attack = {"kind": state["attackKind"], "impactIn": finite(max(0, state["attackImpactAt"] - elapsed))}
        view.update({
            "role": "Cat",
            "self": {
                "lane": cat.get("lane"),
                "cooldown": finite(cat.get("cooldown")),
                "energy": finite(cat.get("energy")),
                "trapLane": None if cat.get("trapLane") == NO_LANE else cat.get("trapLane"),
                "trapActiveIn": finite(max(0, cat.get("trapAt", 0) - elapsed)) if cat.get("trapLane") != NO_LANE else None,
            },
            "visibleCart": {
                "lane": state["lane"],
                "lanePosition": finite(state["lanePosition"]),
                "lives": state["lives"],
                "jumping": state.get("jumpUntil", 0) > elapsed,
                "guarding": state.get("guardUntil", 0) > elapsed,
            },
            "activeAttack": attack,
        })
    else:
        raise ValueError(seat)
    if seat == "Cat":
        # The opposing player does not receive rider-only progression, score or
        # course-negotiation state. Cart lane, damage feedback and defense poses
        # remain because they are visible in the world.
        for key in ("coins", "score", "combo", "course", "level", "segment"):
            view.pop(key, None)
    assert_public_view(view, seat)
    return view


def collect_keys(value, output):
    if isinstance(value, dict):
        for key, child in value.items():
            output.add(key)
            collect_keys(child, output)
    elif isinstance(value, list):
        for child in value:
            collect_keys(child, output)


def assert_public_view(view, seat):
    keys = set()
    collect_keys(view, keys)
    forbidden = {
        "Front": {"cat", "visibleCat", "catAttack", "attackKind", "attackImpactAt", "attackTelegraphAt", "rows"},
        "Rear": {"rows", "forwardRows", "returnCenterIn", "partnerWarning", "energy", "cooldown"},
        "Cat": {"rows", "forwardRows", "decision", "laneSignal", "partnerWarning", "pings", "coins", "score", "combo", "course", "level", "segment"},
    }[seat]
    leaked = sorted(keys & forbidden)
    if leaked:
        raise AssertionError(f"{seat} public view leaks hidden keys: {leaked}")


FRONT_RULES = """You are the Front seat of a two-rider cart fleeing a cat. Team goal: reach the finish with as many lives and coins as possible. You see only the forward track, visible course offers, cart status, and warnings sent by Rear. You never see the cat or its hidden attack state. Rear alone steers the cart: your lane Ping actions are communication, not movement. Jump and Guard are your own defenses. Risk offers more reward, Steady is balanced, Recover is safer. Choose one available action; Wait is a real choice. Return JSON with an English assessment under 12 words, then action and a very short Japanese public intent."""
REAR_RULES = """You are the Rear seat of a two-rider cart fleeing a cat. Team goal: reach the finish with as many lives and coins as possible. You see only the cat behind you, cart lane/status, visible course offers, and lane signals sent by Front. You never see forward rows, obstacles, coins, or forks. You alone steer the cart. Tackle must be met by Front's Jump and Punch by Front's Guard; warn with the matching ping. Dash and traps threaten their lane, so steer away when needed. Choose one available action; Wait is a real choice. Return JSON with an English assessment under 12 words, then action and a very short Japanese public intent."""
CAT_RULES = """You are the Cat opponent, playing against the riders. Your goal is to damage them enough to stop the cart before the finish; passive waiting is losing. You see only your own lane, energy, cooldown and trap state plus the visible cart and riders. You never see rider pings, forward track data, or course negotiations. CatLeft/CatRight change your lane. Tackle and Punch pressure their defenses. Dash threatens the lane you occupy. CatTrap arms a hazard at your current lane. Abilities cost energy and have cooldowns; movement is free. Choose one available cat action; Wait is a real choice when resources or position are poor. Return JSON with an English assessment under 12 words, then action and a very short Japanese public intent."""
RULES = {"Front": FRONT_RULES, "Rear": REAR_RULES, "Cat": CAT_RULES}


def cat_actions(opponent):
    actions = ["CatLeft", "CatRight"]
    if opponent in ("Attacker", "HybridCat"):
        actions += ["CatTackle", "CatPunch"]
    if opponent in ("Chaser", "HybridCat"):
        actions.append("CatDash")
    if opponent in ("Director", "HybridCat"):
        actions.append("CatTrap")
    actions.append("Wait")
    return actions


def ceil_tick(seconds):
    return int(math.ceil((seconds - 1e-8) / DT))


def tick_time(tick):
    return round(tick * DT, 8)


class MatchRunner:
    def __init__(self, model, mode, opponent, evidence_dir):
        self.model = model
        self.mode = mode
        self.opponent = opponent
        self.evidence_dir = evidence_dir
        self.decision_path = evidence_dir / f"decisions-{opponent}.jsonl"
        self.decision_file = self.decision_path.open("w", encoding="utf-8", newline="\n")
        self.sequence = 0
        self.input_sequence = 0
        self.pending = []
        self.recording = []
        self.llm_calls = 0
        self.prompt_tokens = 0
        self.completion_tokens = 0
        self.inference_seconds = 0.0
        self.hits = 0
        self.heals = 0
        self.cat_accepted = 0
        self.cat_rejected = 0
        self.cat_decision_counts = collections.Counter()
        self.seat_decision_counts = collections.Counter()
        self.triggers = set()
        self.warning_planned = set()
        self.seen_ping = {"Front": 0, "Rear": 0}
        self.next_cat_at = 1.0

    def close(self):
        self.decision_file.close()

    def question(self, state, seat, event, actions, opportunity):
        self.sequence += 1
        view = public_view(state, seat)
        view["opportunity"] = opportunity
        assert_public_view(view, seat)
        return {
            "id": f"q{self.sequence:04d}",
            "seat": seat,
            "event": event,
            "actions": list(actions),
            "view": view,
        }

    def collect(self, state):
        questions = []
        elapsed = state["elapsed"]
        row_index = int(state.get("nextRow", 1))
        rows = state.get("rows", [])
        row = rows[row_index - 1] if 0 < row_index <= len(rows) else None
        if row and not state.get("returnAt") and row["time"] >= elapsed:
            window = row.get("window") or 1.5
            key = ("front-track", row_index, round(row["time"], 2), row.get("segment") or 0)
            if row["time"] - elapsed <= window + 1e-6 and key not in self.triggers:
                self.triggers.add(key)
                questions.append(self.question(state, "Front", "track", ["PingLeft", "PingCenter", "PingRight", "Wait"], {
                    "kind": "laneSignal",
                    "rowIn": finite(row["time"] - elapsed),
                    "safeLane": lane(row["targetLane"]),
                    "bonusLane": lane(row["bonusLane"]) if row.get("bonusLane") is not None else None,
                    "recoveryLane": lane(-row["bonusLane"]) if row.get("bonusLane") is not None and state["lives"] < 5 else None,
                    "prompt": "Choose which lane signal to send to Rear for this visible row.",
                }))
        if state.get("returnAt"):
            key = ("front-return", round(state["returnAt"], 3))
            if key not in self.triggers:
                self.triggers.add(key)
                questions.append(self.question(state, "Front", "return", ["PingLeft", "PingCenter", "PingRight", "Wait"], {
                    "kind": "returnSignal",
                    "returnIn": finite(state["returnAt"] - elapsed),
                    "prompt": "Choose which lane signal to send for the visible timed return.",
                }))
        decision = state.get("decision", 0)
        if decision:
            key = ("rear-prefer", decision, len(state.get("history", "")))
            if key not in self.triggers:
                self.triggers.add(key)
                questions.append(self.question(state, "Rear", "prefer", ["PreferRisk", "PreferSteady", "PreferRecover", "Wait"], {
                    "kind": "coursePreference",
                    "prompt": "Choose which course offer you recommend.",
                }))
            key = ("front-choose", decision, len(state.get("history", "")))
            if state["decisionEnd"] - elapsed <= 2.8 and key not in self.triggers:
                self.triggers.add(key)
                questions.append(self.question(state, "Front", "choose", ["ChooseRisk", "ChooseSteady", "ChooseRecover", "Wait"], {
                    "kind": "courseChoice",
                    "prompt": "Choose the course offer, considering Rear's visible preference if present.",
                }))
        rear_ping = state["pings"]["Rear"]
        if rear_ping.get("id", 0) > self.seen_ping["Rear"] and rear_ping.get("text"):
            self.seen_ping["Rear"] = rear_ping["id"]
            questions.append(self.question(state, "Rear", "steer", ["GoLeft", "GoCenter", "GoRight", "Wait"], {
                "kind": "laneSignalRead",
                "signal": rear_ping["text"],
                "prompt": "Choose the cart destination lane after reading Front's signal.",
            }))
        front_ping = state["pings"]["Front"]
        if front_ping.get("id", 0) > self.seen_ping["Front"] and front_ping.get("text"):
            self.seen_ping["Front"] = front_ping["id"]
            questions.append(self.question(state, "Front", "defend", ["Jump", "Guard", "Wait"], {
                "kind": "warningRead",
                "signal": front_ping["text"],
                "rule": "ジャンプ means Jump. ガード means Guard. The warning names the defense Rear believes is needed.",
                "prompt": "Choose your defense after reading Rear's warning.",
            }))
        cat = state.get("cat") or {}
        if cat.get("trapLane") != NO_LANE and cat.get("trapAt", 0) > elapsed:
            key = ("rear-trap", round(cat.get("trapAt", 0), 3), cat.get("trapLane"))
            if key not in self.triggers:
                self.triggers.add(key)
                questions.append(self.question(state, "Rear", "trap", ["GoLeft", "GoCenter", "GoRight", "Wait"], {
                    "kind": "trapDodge",
                    "trapLane": lane(cat.get("trapLane")),
                    "trapActiveIn": finite(cat.get("trapAt", 0) - elapsed),
                    "rule": "The trap damages the cart only if the cart is in trapLane when it activates; any other lane is safe. Moving one lane takes 0.25 seconds.",
                    "prompt": "Choose the cart destination lane to avoid the visible cat trap.",
                }))
        attack_active = state.get("attackKind") and not state.get("attackResolved", True) and state.get("attackImpactAt", 1000) < 100
        if attack_active:
            attack_index = int(state.get("attackIndex", 0))
            impact_in = state["attackImpactAt"] - elapsed
            key = ("rear-attack", attack_index, state["attackKind"])
            if key not in self.triggers and elapsed >= state.get("attackTelegraphAt", 0):
                self.triggers.add(key)
                if state["attackKind"] == "Dash":
                    questions.append(self.question(state, "Rear", "dash", ["GoLeft", "GoCenter", "GoRight", "Wait"], {
                        "kind": "dashDodge",
                        "attack": "Dash",
                        "catLane": lane(cat.get("lane", 0)),
                        "impactIn": finite(impact_in),
                        "rule": "Dash damages the cart only if cartLane equals catLane at impact; any other lane is safe. Moving one lane takes 0.25 seconds.",
                        "prompt": "Choose the cart destination lane to dodge the visible cat dash.",
                    }))
                else:
                    questions.append(self.question(state, "Rear", "warn", [
                        "PingJumpNow", "PingJumpLate", "PingGuardNow", "PingGuardLate", "Wait",
                    ], {
                        "kind": "defenseWarning",
                        "attack": state["attackKind"],
                        "impactIn": finite(impact_in),
                        "rule": "Tackle is countered only by Jump; Punch is countered only by Guard. Jump and Guard protection each last only 0.85 seconds after Front acts. A Jump or Guard ping tells Front which defense to use. Late sends the warning near impact.",
                        "actionMeaning": {
                            "PingJumpNow": "Immediately tell Front to Jump",
                            "PingJumpLate": "Tell Front to Jump near impact",
                            "PingGuardNow": "Immediately tell Front to Guard",
                            "PingGuardLate": "Tell Front to Guard near impact",
                        },
                        "prompt": "Choose whether and when to warn Front about the visible cat attack.",
                    }))
            urgent_key = ("rear-attack-urgent", attack_index, state["attackKind"])
            if (
                state["attackKind"] in ("Tackle", "Punch")
                and impact_in <= 0.75
                and attack_index not in self.warning_planned
                and urgent_key not in self.triggers
            ):
                self.triggers.add(urgent_key)
                questions.append(self.question(state, "Rear", "warnUrgent", ["PingJumpNow", "PingGuardNow", "Wait"], {
                    "kind": "urgentDefenseWarning",
                    "attack": state["attackKind"],
                    "impactIn": finite(impact_in),
                    "rule": "Tackle is countered only by Jump; Punch is countered only by Guard.",
                    "actionMeaning": {
                        "PingJumpNow": "Immediately tell Front to Jump",
                        "PingGuardNow": "Immediately tell Front to Guard",
                    },
                    "prompt": "The attack is imminent; choose an immediate warning or explicitly wait.",
                }))
        if self.opponent != "CPU" and elapsed + 1e-8 >= self.next_cat_at:
            while self.next_cat_at <= elapsed + 1e-8:
                self.next_cat_at += CAT_INTERVAL
            questions.append(self.question(state, "Cat", "act", cat_actions(self.opponent), {
                "kind": "catTurn",
                "prompt": "Choose your next cat action from the abilities visible for this opponent variant.",
            }))
        return questions

    def ask_all(self, questions):
        def one(question):
            data = {
                "availableActions": question["actions"],
                "publicView": question["view"],
                "replyContract": "Choose exactly one available action. Do not use hidden information.",
            }
            last_error = None
            for _ in range(2):
                try:
                    return question, self.model.ask(RULES[question["seat"]], data, question["actions"])
                except Exception as error:
                    last_error = error
                    time.sleep(0.2)
            raise last_error

        with concurrent.futures.ThreadPoolExecutor(max_workers=min(3, len(questions))) as executor:
            return list(executor.map(one, questions))

    def align_delay(self, state, seat, delay):
        current_tick = int(round(state["elapsed"] / DT))
        raw_tick = ceil_tick(state["elapsed"] + delay)
        return max(current_tick + 1, raw_tick)

    def schedule(self, state, question, answer):
        seat = question["seat"]
        action = answer["action"]
        base_delay = REACTION[seat]
        scheduled = []
        if action == "Wait":
            return scheduled
        if question["event"] in ("steer", "dash", "trap"):
            destination = {"GoLeft": -1, "GoCenter": 0, "GoRight": 1}.get(action)
            if destination is None:
                raise RuntimeError(f"unexpected destination action {action}")
            delta = destination - int(state["lane"])
            if delta:
                primitive = "Right" if delta > 0 else "Left"
                first = self.align_delay(state, seat, base_delay)
                for index in range(abs(delta)):
                    tick = first + index * INPUT_GAP_TICKS
                    scheduled.append({"tick": tick, "seat": seat, "action": primitive})
        elif question["event"] in ("warn", "warnUrgent"):
            if action.startswith("PingJump"):
                primitive = "PingJump"
            elif action.startswith("PingGuard"):
                primitive = "PingGuard"
            else:
                raise RuntimeError(f"unexpected warning action {action}")
            delay = base_delay
            if action.endswith("Late"):
                desired = state["attackImpactAt"] - 0.65
                delay = max(base_delay, desired - state["elapsed"])
            tick = self.align_delay(state, seat, delay)
            scheduled.append({"tick": tick, "seat": seat, "action": primitive})
        else:
            tick = self.align_delay(state, seat, base_delay)
            scheduled.append({"tick": tick, "seat": seat, "action": action})
        for item in scheduled:
            self.input_sequence += 1
            item.update({
                "sequence": self.input_sequence,
                "decision": question["id"],
                "intent": answer["intent"],
            })
            self.pending.append(item)
        self.pending.sort(key=lambda item: (item["tick"], item["sequence"]))
        return scheduled

    def decide(self, state, questions):
        for question, answer in self.ask_all(questions):
            self.llm_calls += 1
            usage = answer.get("usage") or {}
            self.prompt_tokens += int(usage.get("prompt_tokens") or 0)
            self.completion_tokens += int(usage.get("completion_tokens") or 0)
            self.inference_seconds += float(answer.get("inferenceSeconds") or 0)
            self.seat_decision_counts[question["seat"]] += 1
            if question["seat"] == "Cat":
                self.cat_decision_counts[answer["action"]] += 1
            scheduled = self.schedule(state, question, answer)
            if question["event"] in ("warn", "warnUrgent") and answer["action"] != "Wait":
                self.warning_planned.add(int(state.get("attackIndex", 0)))
            append_jsonl(self.decision_file, {
                "id": question["id"],
                "opponent": self.opponent,
                "at": finite(state["elapsed"]),
                "seat": question["seat"],
                "event": question["event"],
                "publicView": question["view"],
                "availableActions": question["actions"],
                "assessment": answer["assessment"],
                "action": answer["action"],
                "intent": answer["intent"],
                "scheduledInputs": [
                    {"tick": item["tick"], "at": tick_time(item["tick"]), "seat": item["seat"], "action": item["action"]}
                    for item in scheduled
                ],
                "rawModelContent": answer["raw"],
                "inferenceSeconds": answer["inferenceSeconds"],
                "usage": answer.get("usage"),
                "systemFingerprint": answer.get("systemFingerprint"),
            })

    def apply_due(self, bridge, state):
        current_tick = int(round(state["elapsed"] / DT))
        while self.pending and self.pending[0]["tick"] <= current_tick:
            item = self.pending.pop(0)
            before_cat = dict(state.get("cat") or {})
            before_attack = (state.get("attackIndex"), state.get("attackKind"), state.get("attackResolved"))
            if item["seat"] == "Cat":
                state = bridge.call(op="catInput", action=item["action"])
            else:
                state = bridge.call(op="input", seat=item["seat"], action=item["action"])
            applied_at = state["elapsed"]
            accepted = True
            if item["seat"] == "Cat":
                after_cat = dict(state.get("cat") or {})
                after_attack = (state.get("attackIndex"), state.get("attackKind"), state.get("attackResolved"))
                accepted = before_cat != after_cat or before_attack != after_attack
                if accepted:
                    self.cat_accepted += 1
                else:
                    self.cat_rejected += 1
            entry = {
                # Keep the exact simulated application time. Rounding this value to
                # a display tick can move a trap or attack across a frame boundary.
                "at": float(applied_at),
                "tick": item["tick"],
                "seat": item["seat"],
                "action": item["action"],
                "decision": item["decision"],
                "appliedAt": float(applied_at),
            }
            if item["seat"] == "Cat":
                entry["accepted"] = accepted
            self.recording.append(entry)
            append_jsonl(self.decision_file, {"inputApplied": entry, "opponent": self.opponent})
        return state

    def play(self):
        with Bridge() as bridge:
            state = bridge.call(op="new", mode=self.mode, opponent=self.opponent)
            if not state.get("contract", {}).get("hasCatInput") or not state.get("contract", {}).get("hasOpponent"):
                raise RuntimeError("Round does not expose the required opponent/cat contract")
            previous_lives = state["lives"]
            guard = 0
            while state["status"] == "Running" and guard < 2400:
                guard += 1
                state = self.apply_due(bridge, state)
                questions = self.collect(state)
                if questions:
                    self.decide(state, questions)
                state = bridge.call(op="step", dt=DT)
                if state["lives"] < previous_lives:
                    self.hits += previous_lives - state["lives"]
                elif state["lives"] > previous_lives:
                    self.heals += state["lives"] - previous_lives
                previous_lives = state["lives"]
            if state["status"] == "Running":
                raise RuntimeError("round exceeded the expected simulation tick budget")
            return {
                "opponent": self.opponent,
                "mode": self.mode,
                "status": state["status"],
                "finishReason": state.get("finishReason", ""),
                "elapsed": finite(state["elapsed"]),
                "lives": state["lives"],
                "coins": state["coins"],
                "score": state["score"],
                "combo": state["combo"],
                "bonusScore": state["bonusScore"],
                "hits": self.hits,
                "heals": self.heals,
                "recording": self.recording,
                "inputCount": len(self.recording),
                "catInputs": sum(1 for item in self.recording if item["seat"] == "Cat"),
                "catActionCounts": dict(sorted(collections.Counter(item["action"] for item in self.recording if item["seat"] == "Cat").items())),
                "catDecisionCounts": dict(sorted(self.cat_decision_counts.items())),
                "seatDecisionCounts": dict(sorted(self.seat_decision_counts.items())),
                "catAccepted": self.cat_accepted,
                "catRejected": self.cat_rejected,
                "llmCalls": self.llm_calls,
                "promptTokens": self.prompt_tokens,
                "completionTokens": self.completion_tokens,
                "inferenceSeconds": round(self.inference_seconds, 3),
                "decisionLog": str(self.decision_path.as_posix()),
            }


def lua_quote(value):
    return json.dumps(str(value), ensure_ascii=False)


def lua_value(value, indent=0):
    pad = "\t" * indent
    if isinstance(value, dict):
        parts = ["{"]
        for key, child in value.items():
            parts.append(f"{pad}\t{key} = {lua_value(child, indent + 1)},")
        parts.append(pad + "}")
        return "\n".join(parts)
    if isinstance(value, list):
        parts = ["{"]
        for child in value:
            parts.append(f"{pad}\t{lua_value(child, indent + 1)},")
        parts.append(pad + "}")
        return "\n".join(parts)
    if isinstance(value, str):
        return lua_quote(value)
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return "nil"
    return repr(value)


def recording_module(result, model_props, evidence_path):
    inputs = []
    for item in result["recording"]:
        inputs.append({"at": item["at"], "seat": item["seat"], "action": item["action"]})
    data = {
        "version": 1,
        "mode": result["mode"],
        "opponent": result["opponent"],
        "dt": DT,
        "generatedBy": "games/tandem-rails/playtest/llm_match.py",
        "model": Path(model_props.get("model_path", "local")).name,
        "decisionLog": str(evidence_path.as_posix()),
        "inputs": inputs,
        "result": {
            "status": result["status"],
            "finishReason": result["finishReason"],
            "elapsed": result["elapsed"],
            "lives": result["lives"],
            "coins": result["coins"],
            "score": result["score"],
        },
    }
    body = lua_value(data)
    return "--!strict\n\n-- Generated by llm_match.py from real local-model decisions. Do not edit by hand.\nreturn table.freeze(" + body + ")\n"


def write_module(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(path.suffix + ".tmp")
    temp.write_text(content, encoding="utf-8", newline="\n")
    temp.replace(path)


def compare_results(results):
    best_score = max(results.values(), key=lambda item: (item["score"], item["lives"], item["coins"]))
    best_survival = max(results.values(), key=lambda item: (item["lives"], -item["hits"], item["score"]))
    return {
        "bestScoreOpponent": best_score["opponent"],
        "bestSurvivalOpponent": best_survival["opponent"],
        "rankedByScore": [
            {"opponent": item["opponent"], "score": item["score"], "lives": item["lives"], "coins": item["coins"], "status": item["status"]}
            for item in sorted(results.values(), key=lambda x: (x["score"], x["lives"], x["coins"]), reverse=True)
        ],
    }


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["Classic", "Routes", "Purpose", "Difficulty", "Hybrid"], default="Hybrid")
    parser.add_argument("--opponents", default=",".join(OPPONENTS))
    parser.add_argument("--port", type=int, default=int(os.environ.get("KL_LLM_PORT", "18087")))
    parser.add_argument("--model", default="local")
    parser.add_argument("--evidence-dir", required=True, help="New or empty run directory")
    parser.add_argument("--recording-module", help="New replay file (default: replay.luau in run directory)")
    parser.add_argument("--select-opponent", default="HybridCat")
    args = parser.parse_args(argv)

    evidence_dir = Path(args.evidence_dir)
    if evidence_dir.exists() and any(evidence_dir.iterdir()):
        parser.error("use an empty evidence directory to preserve previous decisions")
    if not args.recording_module:
        args.recording_module = str(evidence_dir / "replay.luau")
    if Path(args.recording_module).exists():
        parser.error("recording already exists; choose a new path")
    evidence_dir.mkdir(parents=True, exist_ok=True)
    opponents = [item.strip() for item in args.opponents.split(",") if item.strip()]
    invalid = sorted(set(opponents) - set(OPPONENTS))
    if not opponents or len(set(opponents)) != len(opponents):
        parser.error("choose one or more distinct opponents")
    if invalid:
        raise SystemExit(f"unknown opponents: {invalid}")
    model = LocalLLM(args.port, args.model)
    model_evidence = {
        "port": args.port,
        "model": args.model,
        "modelPath": model.props.get("model_path"),
        "modelFtype": model.props.get("model_ftype"),
        "context": model.props.get("n_ctx"),
        "startedAt": datetime.now(timezone.utc).isoformat(),
    }
    dump_json(evidence_dir / "model-server.json", model_evidence)

    results = {}
    for opponent in opponents:
        print(f"[llm-match] running {opponent}", flush=True)
        runner = MatchRunner(model, args.mode, opponent, evidence_dir)
        try:
            result = runner.play()
        finally:
            runner.close()
        results[opponent] = result
        dump_json(evidence_dir / f"inputs-{opponent}.json", {
            "mode": result["mode"],
            "opponent": opponent,
            "dt": DT,
            "inputs": result["recording"],
            "result": {key: result[key] for key in ("status", "finishReason", "elapsed", "lives", "coins", "score")},
        })
        print(
            f"[llm-match] {opponent}: {result['status']} score={result['score']} "
            f"lives={result['lives']} inputs={result['inputCount']} llmCalls={result['llmCalls']}",
            flush=True,
        )

    comparison = compare_results(results) if results else {}
    selected_name = args.select_opponent if args.select_opponent in results else next(iter(results))
    selected = results[selected_name]
    module_content = recording_module(selected, model.props, Path(selected["decisionLog"]))
    write_module(Path(args.recording_module), module_content)

    report = {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "mode": args.mode,
        "dt": DT,
        "catDecisionIntervalSeconds": CAT_INTERVAL,
        "reactionSeconds": REACTION,
        "model": model_evidence,
        "opponents": results,
        "comparison": comparison,
        "recordingModule": str(Path(args.recording_module).as_posix()),
        "recordingOpponent": selected_name,
        "recordingInputCount": len(selected["recording"]),
        "seatDecisionCounts": {name: results[name]["seatDecisionCounts"] for name in results},
        "evidenceFiles": {
            "modelServer": str((evidence_dir / "model-server.json").as_posix()),
            "decisionLogs": {name: results[name]["decisionLog"] for name in results},
            "inputRecordings": {name: str((evidence_dir / f"inputs-{name}.json").as_posix()) for name in results},
        },
    }
    dump_json(evidence_dir / "opponent-comparison.json", report)
    print(json.dumps({
        "recordingModule": report["recordingModule"],
        "recordingOpponent": selected_name,
        "comparison": comparison,
        "results": {
            name: {key: result[key] for key in ("status", "score", "lives", "coins", "hits", "inputCount", "catInputs", "llmCalls")}
            for name, result in results.items()
        },
    }, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
