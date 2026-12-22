"""Seat-local decisions shared by simulated and networked rounds."""
import json
import math
import runpy
from pathlib import Path

_seats = runpy.run_path(str(Path(__file__).with_name('seat_rules.py')))
RULES = _seats['RULES']
check_view = _seats['assert_public_view']

LANES = {-1: "Left", 0: "Center", 1: "Right"}
GO_DESTINATIONS = {"GoLeft": -1, "GoCenter": 0, "GoRight": 1}
TERMINAL = {"Clear", "Failed"}
NO_LANE = 99

QUESTIONS = {
    "track": "Which lane should you signal to Rear? nextLane is the safe route. Wait sends nothing.",
    "steer": "Choose a destination based on the new ping: 左 Left, 中央 Center, 右 Right. Wait ignores the ping.",
    "cat": "Warn Front about the visible attack: Tackle needs Jump, Punch needs Guard. Wait sends no warning.",
    "dash": "Choose the cart destination lane to dodge the visible cat dash. Wait keeps the current lane.",
    "trap": "Choose the cart destination lane to avoid the visible cat trap. Wait keeps the current lane.",
    "defend": "Which defense covers impact? ジャンプ means Jump, ガード Guard. Late centers the defense on impact. Wait skips defense.",
    "return": "Which lane should you signal for the timed return to center?",
    "vote": "Which offer do you want to recommend for the upcoming section?",
    "choose": "Which offer best balances your priorities and the partner preference?",
    "act": "Choose your next cat action from the legal actions for this opponent variant. Wait keeps position and resources.",
}

DESCRIPTIONS = {
    "PingLeft": "Signal the left lane",
    "PingCenter": "Signal the center lane",
    "PingRight": "Signal the right lane",
    "GoLeft": "Move to the left lane",
    "GoCenter": "Move to the center lane",
    "GoRight": "Move to the right lane",
    "PingJump": "Warn partner to jump against a tackle",
    "PingGuard": "Warn partner to guard against a punch",
    "Jump": "Jump as soon as possible",
    "JumpLate": "Jump just before impact",
    "Guard": "Guard as soon as possible",
    "GuardLate": "Guard just before impact",
    "PreferRisk": "Recommend the Risk offer",
    "PreferSteady": "Recommend the Steady offer",
    "PreferRecover": "Recommend the Recover offer",
    "ChooseRisk": "Take the Risk offer",
    "ChooseSteady": "Take the Steady offer",
    "ChooseRecover": "Take the Recover offer",
    "CatLeft": "Move the cat one lane left",
    "CatRight": "Move the cat one lane right",
    "CatDash": "Dash through the cat's current lane",
    "CatTackle": "Telegraph a tackle that Jump counters",
    "CatPunch": "Telegraph a punch that Guard counters",
    "CatTrap": "Arm a trap in the cat's current lane",
    "Wait": "Skip this opportunity without acting",
}

def finite(value):
    return type(value) in (int, float) and math.isfinite(value)


def lane_name(value):
    if value is None or value == NO_LANE:
        return None
    return LANES.get(int(round(value)))


def defense_delay(action, delay, seconds_left):
    return max(delay, seconds_left - 0.4) if action.endswith("Late") else delay


def criteria_for(actions, offers=None):
    criteria = {}
    for action in actions:
        choice = action.removeprefix("Prefer").removeprefix("Choose")
        if offers and choice in offers:
            offer = offers[choice]
            criteria[action] = (f"Level {offer['level']}, coins per row {offer['coinsPerNormalRow']}, "
                                f"healing rows {offer['healingRows']}")
        else:
            criteria[action] = DESCRIPTIONS[action]
    return criteria


def base_view(state, elapsed, role):
    view = {
        "elapsed": round(elapsed, 3),
        "status": state.get("status"),
        "mode": state.get("mode"),
        "opponent": state.get("opponent"),
        "lives": state.get("lives"),
    }
    if role == "Cat":
        return view
    view.update({
        "score": state.get("score"),
        "combo": state.get("combo"),
        "lane": lane_name(state.get("lane") or 0),
        "level": state.get("level"),
        "course": state.get("course") or "",
        "segment": state.get("segment") or 0,
    })
    return view


class SeatTracker:
    def __init__(self, role, public_check=None):
        self.role = role
        self.public_check = public_check
        self.track_key = None
        self.return_at = None
        self.votes = set()
        self.choices = set()
        self.ping_id = 0
        self.attack_active = False
        self.traps = set()
        self.next_cat_at = 1.0
        self.cat_turn = 0

    def event(self, role, name, actions, state, elapsed, extra, delay, offers=None, action_windows=None):
        view = base_view(state, elapsed, role)
        view.update({key: value for key, value in extra.items() if value is not None})
        request = {
            "role": role,
            "event": name,
            "question": QUESTIONS[name],
            "criteria": criteria_for(actions, offers),
            "view": view,
            "actions": actions,
            "budget": delay,
            "epoch": 0 if role == "Cat" else max(state.get("decision") or 0, state.get("segment") or 0),
            "replan": role != "Cat" and (state.get("decision") or 0) > 0,
        }
        if action_windows:
            request["actionWindows"] = action_windows
        if self.public_check:
            self.public_check(view, role)
        return request

    def poll(self, state, elapsed, players, offset):
        if state.get("status") != "Running":
            return []
        role = self.role
        player = players[role]
        reaction = player["reaction"] + offset
        cue = player.get("cue", player["reaction"]) + offset
        found = []

        if role == "Front" and not state.get("decision"):
            next_lane = state.get("nextLane")
            row_at = state.get("nextRowAt")
            key = (round(row_at, 3), int(round(next_lane))) if next_lane is not None and finite(row_at) else None
            if key is None:
                self.track_key = None
            elif key != self.track_key:
                self.track_key = key
                found.append((self.event(role, "track", ["PingLeft", "PingCenter", "PingRight", "Wait"], state, elapsed, {
                    "nextLane": lane_name(next_lane),
                    "bonusLane": lane_name(state.get("bonusLane")),
                    "recoveryLane": lane_name(state.get("recoveryLane")),
                    "rowIn": round(max(0, row_at - elapsed), 2),
                }, cue), "signal"))
            return_at = state.get("returnAt")
            if return_at is None:
                self.return_at = None
            elif return_at != self.return_at:
                self.return_at = return_at
                found.append((self.event(role, "return", ["PingLeft", "PingCenter", "PingRight", "Wait"], state, elapsed, {
                    "returnAt": return_at,
                }, cue), "signal"))

        decision = state.get("decision") or 0
        if decision > 0 and role != "Cat":
            offers = state.get("offers")
            if role == "Rear" and decision not in self.votes:
                self.votes.add(decision)
                request = self.event(role, "vote", ["PreferRisk", "PreferSteady", "PreferRecover", "Wait"], state, elapsed,
                                     {"offers": offers}, cue, offers=offers)
                found.append((request, "course"))
            ends_in = state.get("decisionEndsIn")
            if role == "Front" and decision not in self.choices and finite(ends_in) and ends_in <= 2.8:
                self.choices.add(decision)
                request = self.event(role, "choose", ["ChooseRisk", "ChooseSteady", "ChooseRecover", "Wait"], state, elapsed,
                                     {"offers": offers, "preference": state.get("preference") or ""}, cue, offers=offers)
                found.append((request, "course"))

        ping_id = state.get("pingId") or 0
        ping_text = state.get("pingText") or ""
        if ping_id > self.ping_id and ping_text:
            self.ping_id = ping_id
            if role == "Rear" and any(marker in ping_text for marker in ("左", "中央", "右")):
                found.append((self.event(role, "steer", ["GoLeft", "GoCenter", "GoRight", "Wait"], state, elapsed,
                                         {"ping": ping_text}, reaction), "read", ping_text))
            elif role == "Front" and any(marker in ping_text for marker in ("ジャンプ", "ガード")):
                seconds_left = round(max(0, state.get("timeToImpact") or 0), 1)
                actions = ["Jump", "Guard", "JumpLate", "GuardLate", "Wait"]
                windows = {}
                for action in actions[:-1]:
                    start = defense_delay(action, reaction, seconds_left)
                    windows[action] = {"start": start, "duration": state["jumpDuration" if action.startswith("Jump") else "guardDuration"]}
                found.append((self.event(role, "defend", actions, state, elapsed,
                                         {"ping": ping_text, "secondsLeft": round(seconds_left, 1)}, reaction,
                                         action_windows=windows), "read", ping_text))

        if role == "Rear":
            attack = state.get("attack") or ""
            if attack and not self.attack_active:
                if attack == "Dash":
                    found.append((self.event(role, "dash", ["GoLeft", "GoCenter", "GoRight", "Wait"], state, elapsed, {
                        "attack": attack,
                        "catLane": lane_name(state.get("catLane")),
                        "impactIn": round(max(0, state.get("timeToImpact") or 0), 2),
                    }, reaction), "hazard"))
                elif attack in ("Tackle", "Punch"):
                    found.append((self.event(role, "cat", ["PingJump", "PingGuard", "Wait"], state, elapsed,
                                             {"attack": attack}, cue), "hazard"))
            self.attack_active = bool(attack)

            trap_lane = state.get("trapLane")
            trap_at = state.get("trapAt") or 0
            if trap_lane not in (None, NO_LANE) and trap_at > elapsed:
                key = (round(trap_at, 3), int(round(trap_lane)))
                if key not in self.traps:
                    self.traps.add(key)
                    found.append((self.event(role, "trap", ["GoLeft", "GoCenter", "GoRight", "Wait"], state, elapsed, {
                        "trapLane": lane_name(trap_lane),
                        "trapActiveIn": round(max(0, trap_at - elapsed), 2),
                    }, reaction), "hazard"))

        if role == "Cat" and elapsed + 1e-6 >= self.next_cat_at:
            while self.next_cat_at <= elapsed + 1e-6:
                self.next_cat_at += 3.0
            self.cat_turn += 1
            actions = state["catActions"]
            extra = {
                "cartLane": lane_name(state.get("lane") or 0),
                "cartLanePosition": round(state.get("lanePosition") or 0, 3),
                "catLane": lane_name(state.get("catLane") or 0),
                "energy": round(state.get("catEnergy") or 0, 1),
                "cooldown": round(state.get("catCooldown") or 0, 2),
                "trapLane": lane_name(state.get("trapLane")),
                "cartJumping": bool(state.get("jumping")),
                "cartGuarding": bool(state.get("guarding")),
                "activeAttack": state.get("attack") or "",
            }
            request = self.event(role, "act", actions, state, elapsed, extra, reaction)
            if self.cat_turn % 2 == 0:
                request["replan"] = True
            found.append((request, "cat"))
        return found


def input_chain(request, action, lane_numeric):
    if action == "Wait":
        return []
    delay = request["budget"]
    primitive = action
    if action in ("JumpLate", "GuardLate"):
        delay = defense_delay(action, delay, request["view"].get("secondsLeft") or 0)
        primitive = action.removesuffix("Late")
    if request["event"] in ("steer", "dash", "trap") and action in GO_DESTINATIONS:
        delta = GO_DESTINATIONS[action] - lane_numeric
        if delta == 0:
            return []
        primitive = "Right" if delta > 0 else "Left"
        return [(delay + index * 0.15, primitive) for index in range(abs(delta))]
    return [(delay, primitive)]


def controller_for(trial, role):
    controllers = trial.get('controllers')
    if controllers is not None and role in controllers:
        return controllers[role]
    if role == 'Cat':
        return 'cpu'
    return 'agent' if role in trial['players'] else 'cpu'


def bind(trial, act):
    controllers = trial.get('controllers')
    if controllers is not None:
        missing = [role for role, controller in controllers.items()
                   if controller == 'agent' and role not in trial['players']]
        if missing:
            raise ValueError(f'agent seats missing player profiles: {missing}')
    trackers = {role: SeatTracker(role, check_view) for role in trial['players']
                if controller_for(trial, role) == 'agent'}

    def respond(message):
        if 'seats' not in message:
            return act(message)
        commands = []
        for role, tracker in trackers.items():
            state = message['seats'][role]
            lane_numeric = state.get('lane')
            if lane_numeric is None:
                lane_numeric = 0
            for request, kind, *extra in tracker.poll(state, state['elapsed'], trial['players'], trial['offset']):
                action = act(request)
                if action not in request['actions']:
                    raise ValueError(f'invalid {role} action: {action}')
                commands.append(dict(role=role, action=action, read=extra[0] if kind == 'read' else None,
                                     inputs=input_chain(request, action, lane_numeric)))
        return json.dumps(commands, ensure_ascii=False)
    return respond
