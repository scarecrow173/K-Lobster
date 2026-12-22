import asyncio
import re
import runpy
import time
from pathlib import Path

from play_studio_agent import RoundDriver, finite

_seats = runpy.run_path(str(Path(__file__).with_name('seat_protocol.py')))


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


SeatTracker = _seats['SeatTracker']


class Driver(RoundDriver):
    roles = ('Front', 'Rear', 'Cat', 'Spectator')
    rules = _seats['RULES']
    state_key = 'tandem'
    countdowns = ('decisionEndsIn', 'timeToImpact')

    def __init__(self, outer, trial, act):
        super().__init__(outer, trial, act)
        self.trackers = {role: SeatTracker(role, _seats['check_view']) for role in self.rules}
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
        raise RuntimeError(f"opponent did not become {self.trial['opponent']}: {opponent}")

    input_chain = staticmethod(_seats['input_chain'])

    async def start_round(self, observed):
        status = observed["Front"][0].get("status")
        if status == "Running":
            raise RuntimeError("studio-agent cannot attach to a round that is already running")
        observed = await self.reset_lobby(observed)
        observed = await self.arrange_seats()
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
        if front.get('status') in _seats['TERMINAL']:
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
