import asyncio
import re
import runpy
import time
from pathlib import Path

from play_studio_agent import RoundDriver, finite

_match = runpy.run_path(str(Path(__file__).with_name('llm_match.py')))


def add_arguments(parser):
    parser.add_argument('--cat-persona', default='cat-regular')
    parser.add_argument('--opponent', default='HybridCat', choices=('Attacker', 'Chaser', 'Director', 'HybridCat'))


def prepare_trial(args, folder, trial, read):
    if not re.fullmatch('[A-Za-z0-9_-]+', args.cat_persona):
        raise ValueError('use a simple cat persona id')
    persona = args.cat_persona
    path = folder / f"{persona}.json"
    if not path.is_file() or persona not in read(folder / "motives.json"):
        raise ValueError(f"unknown cat persona: {persona}")
    profile = read(path)
    if not isinstance(profile.get("style"), str) or not finite(profile.get("reaction")):
        raise ValueError(f"invalid cat persona: {persona}")
    trial["team"]["Cat"] = persona
    trial["players"]["Cat"] = profile
    trial["id"] += f"-cat-{persona}"
    trial['opponent'] = args.opponent


LANES = {-1: "Left", 0: "Center", 1: "Right"}
GO_DESTINATIONS = {"GoLeft": -1, "GoCenter": 0, "GoRight": 1}
TERMINAL = {"Clear", "Failed"}
NO_LANE = 99
CAT_COSTS = {"CatTackle": 30, "CatPunch": 30, "CatDash": 35, "CatTrap": 40}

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

def lane_name(value):
    if value is None or value == NO_LANE:
        return None
    return LANES.get(int(round(value)))


def defense_delay(action, delay, seconds_left):
    return max(delay, seconds_left - 0.4) if action.endswith("Late") else delay


def cat_legal_actions(view):
    opponent = view.get("opponent")
    lane = int(round(view.get("catLane") or 0))
    cooldown = view.get("catCooldown") or 0
    energy = view.get("catEnergy") or 0
    trap_lane = view.get("trapLane")
    trap_active = trap_lane not in (None, NO_LANE)
    attack_active = bool(view.get("attack"))
    dash_locked = attack_active and view.get("attack") == "Dash"
    can_attack = opponent in ("Attacker", "HybridCat")
    can_dash = opponent in ("Chaser", "HybridCat")
    can_trap = opponent in ("Director", "HybridCat")
    actions = []
    if lane > -1 and not dash_locked:
        actions.append("CatLeft")
    if lane < 1 and not dash_locked:
        actions.append("CatRight")
    if can_dash and not attack_active and cooldown <= 0 and energy >= CAT_COSTS["CatDash"]:
        actions.append("CatDash")
    if can_attack and not attack_active and cooldown <= 0 and energy >= CAT_COSTS["CatTackle"]:
        actions.extend(("CatTackle", "CatPunch"))
    if can_trap and not trap_active and cooldown <= 0 and energy >= CAT_COSTS["CatTrap"]:
        actions.append("CatTrap")
    actions.append("Wait")
    return actions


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
            "epoch": max(state.get("decision") or 0, state.get("segment") or 0),
            "replan": (state.get("decision") or 0) > 0,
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

        if role == "Front":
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
        if decision > 0:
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
                seconds_left = max(0, state.get("timeToImpact") or 0)
                actions = ["Jump", "Guard", "JumpLate", "GuardLate", "Wait"]
                windows = {}
                for action in actions[:-1]:
                    start = defense_delay(action, reaction, seconds_left)
                    windows[action] = {"start": start, "duration": 0.85}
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
                                             {"attack": attack}, reaction), "hazard"))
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
            view_state = dict(state, elapsed=elapsed)
            actions = cat_legal_actions(view_state)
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


class Driver(RoundDriver):
    roles = ('Front', 'Rear', 'Cat', 'Spectator')
    rules = _match['RULES']
    state_key = 'tandem'
    countdowns = ('decisionEndsIn', 'timeToImpact')
    sources = (Path(__file__).with_name('llm_match.py'),)

    def __init__(self, outer, trial, act):
        super().__init__(outer, trial, act)
        self.trackers = {role: SeatTracker(role, _match['assert_public_view']) for role in self.rules}
        self.hits = 0
        self.heals = 0
        self.last_lives = None
        self.last_segment = None
        self.last_preference = ""

    async def reset_lobby(self, observed):
        status = observed["Front"][0].get("status")
        if status == "Choosing":
            return observed
        await self.dispatch("Front", "JoinRider")
        await asyncio.sleep(0.15)
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if not await self.dispatch("Front", "ModeMenu"):
                raise RuntimeError("lobby reset input was not accepted by the Front client bridge")
            await asyncio.sleep(0.25)
            observed = await self.observe_roles()
            if observed["Front"][0].get("status") == "Choosing":
                return observed
        raise RuntimeError(f"lobby did not return to Choosing before seat arrangement: {status}")

    async def arrange_seats(self):
        for role in ("Front", "Rear", "Cat"):
            await self.dispatch(role, "Watch")
        await asyncio.sleep(0.2)
        await self.dispatch("Front", "JoinRider")
        await asyncio.sleep(0.15)
        await self.dispatch("Rear", "JoinRider")
        await asyncio.sleep(0.15)
        await self.dispatch("Cat", "JoinCat")
        roles = {}
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            observed = await self.observe_roles()
            roles = {role: row[0].get("role") for role, row in observed.items()}
            if roles == {"Front": "Front", "Rear": "Rear", "Cat": "Cat", "Spectator": "Spectator"}:
                break
            await asyncio.sleep(0.2)
        else:
            raise RuntimeError(f"clients did not take the expected seats: {roles}")

        deadline = time.monotonic() + 8
        rotation = None
        while time.monotonic() < deadline:
            rotation = observed["Front"][0].get("rotation") or 0
            if rotation == 0:
                break
            if not await self.dispatch("Front", "ToggleRotation"):
                raise RuntimeError("rotation reset input was not accepted by the Front client bridge")
            await asyncio.sleep(0.2)
            observed = await self.observe_roles()
        else:
            raise RuntimeError(f"seat rotation did not reset to fixed roles: {rotation}")

        deadline = time.monotonic() + 8
        opponent = ""
        while time.monotonic() < deadline:
            opponent = observed["Front"][0].get("opponent")
            if opponent == self.trial["opponent"]:
                return observed
            if not await self.dispatch("Front", "NextOpponent"):
                raise RuntimeError("opponent selection input was not accepted by the Front client bridge")
            await asyncio.sleep(0.2)
            observed = await self.observe_roles()
        raise RuntimeError(f"opponent did not become {self.trial["opponent"]}: {opponent}")

    def input_chain(self, request, action, lane_numeric):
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

    async def start_round(self, observed):
        status = observed["Front"][0].get("status")
        if status == "Running":
            raise RuntimeError("studio-agent cannot attach to a round that is already running")
        observed = await self.reset_lobby(observed)
        observed = await self.arrange_seats()
        intro_view = {
            "elapsed": 0,
            "lives": 5,
            "score": 250,
            "combo": 0,
            "lane": "Center",
            "level": 3,
        }
        ready = self.act({"event": "start", "view": intro_view})
        if ready != "Ready":
            raise RuntimeError("initial strategy preparation did not finish")
        front_status = observed["Front"][0].get("status")
        if front_status != "Choosing":
            raise RuntimeError(f"cannot start a studio agent round from status {front_status}")
        action = self.outer.config["variants"][self.trial["variant"]]
        if not await self.dispatch("Front", action):
            raise RuntimeError(f"{action} was not accepted by the Front client bridge")
        statuses = {}
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            observed = await self.observe_roles()
            statuses = {role: row[0].get("status") for role, row in observed.items()}
            if all(statuses[role] == "Running" for role in ("Front", "Rear", "Cat")):
                state, corrected, received = observed["Front"]
                self.sync_clock(corrected, received)
                self.last_lives = state.get("lives")
                self.last_segment = state.get("segment") or 0
                return
            await asyncio.sleep(0.1)
        raise RuntimeError(f"round did not start on every participant client: {statuses}")

    def note_team_changes(self, state, elapsed):
        lives = state.get("lives")
        if self.last_lives is not None and lives != self.last_lives:
            if lives < self.last_lives:
                amount = self.last_lives - lives
                self.hits += amount
                self.record("team", "damage", amount, elapsed)
            else:
                amount = lives - self.last_lives
                self.heals += amount
                self.record("team", "heal", amount, elapsed)
        self.last_lives = lives
        segment = state.get("segment") or 0
        if self.last_segment is not None and segment != self.last_segment:
            self.record("team", "partnerVote", self.last_preference, elapsed)
            self.record("team", "course", state.get("course") or "", elapsed)
            self.record("team", "level", state.get("level"), elapsed)
        self.last_segment = segment
        self.last_preference = state.get("preference") or self.last_preference

    def step(self, observed):
        front, elapsed, _ = observed['Front']
        self.note_team_changes(front, elapsed)
        if front.get('status') in TERMINAL:
            return self.result(front)
        for role, tracker in self.trackers.items():
            state, elapsed, _ = observed[role]
            for request, kind, *extra in tracker.poll(state, elapsed, self.trial['players'], self.trial['offset']):
                if kind == 'read':
                    self.record(role, 'read', extra[0], elapsed)
                self.submit_event(role, request, int(round(state.get('lane') or 0)))

    def result(self, state):
        return {
            "clear": state.get("status") == "Clear",
            "mode": state.get("mode"),
            "elapsed": state.get("elapsed"),
            "lives": state.get("lives"),
            "coins": state.get("coins"),
            "score": state.get("score"),
            "bonusScore": state.get("bonusScore"),
            "hits": self.hits,
            "heals": self.heals,
        }
