import asyncio
import json
import re
import runpy
import subprocess
import time
import uuid
from pathlib import Path

from play_studio_agent import INPUT_CONTROLLERS, RoundDriver, finite, lua_quote

_seats = runpy.run_path(str(Path(__file__).with_name('seat_protocol.py')))


def validate_controllers(controllers, runtime):
    if runtime == "studio" and "Cat" not in controllers:
        raise ValueError("Studio needs an explicit Cat controller")


def validate_recording(rows, opponent):
    checked = subprocess.run(["lune", "run", str(Path(__file__).with_name("validateInputs.luau")), opponent or "CPU"],
                             input=json.dumps(rows), text=True, capture_output=True)
    if checked.returncode:
        raise ValueError(checked.stderr.strip() or "invalid gameplay inputs")


def add_arguments(parser):
    parser.add_argument("--rhythm-song", choices=("g1", "g2", "common"),
                        help="play the selected tempo map (default: original fixed-tempo exercise)")
    parser.add_argument("--rhythm-view", choices=("2d", "3d"),
                        help="Studio lanes (2d) or the G-2 rail camera (3d, default for G-2)")
    parser.add_argument("--wait-for-pad", action="store_true",
                        help="wait for the first human pad to press and release A before the rhythm count-in")
    parser.add_argument('--cat-persona', default='cat-regular')
    parser.add_argument('--opponent', default='HybridCat', choices=('CPU', 'Attacker', 'Chaser', 'Director', 'HybridCat'))


def prepare_trial(args, folder, trial, read):
    if getattr(args, "rhythm_song", None):
        raise ValueError("--rhythm-song is for G-1 and G-2 sessions")
    if getattr(args, "rhythm_view", None):
        raise ValueError("--rhythm-view is for G-1 and G-2 Studio sessions")
    if getattr(args, "wait_for_pad", False):
        raise ValueError("--wait-for-pad is for G-1 and G-2 Studio sessions")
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
    session = getattr(args, "session_config", None)
    trial['opponent'] = 'CPU' if session and session.controllers.get("Cat") == "cpu" else args.opponent
    if trial['opponent'] == 'CPU' and not (session and session.controllers.get("Cat") == "cpu"):
        raise ValueError("CPU opponent requires a CPU seat")


SeatTracker = _seats['SeatTracker']


class Driver(RoundDriver):
    sources = tuple(Path(__file__).with_name(name) for name in ("policy.luau", "client.luau"))
    read_inputs_code = """
local folder = game.ServerScriptService.TandemRailsServer
local reader = assert(folder:FindFirstChild("ReadInputs", true), "missing server journal")
return game.HttpService:JSONEncode(reader:Invoke())
"""
    roles = ('Front', 'Rear', 'Cat', 'Spectator')
    rules = _seats['RULES']
    state_key = 'tandem'
    countdowns = ('decisionEndsIn', 'timeToImpact')

    def __init__(self, outer, trial, act):
        super().__init__(outer, trial, act)
        self.roles.extend(outer.server_roles)
        self.token = uuid.uuid4().hex
        self.trackers = {role: SeatTracker(role, _seats['check_view']) for role in self.rules}
        self.hits = 0
        self.heals = 0
        self.last_lives = None
        self.last_segment = None
        self.last_preference = ""

    async def server_seat(self, role, command, action=None):
        args = ", ".join(lua_quote(x) for x in (self.token, role, command, action or ""))
        code = f"""
local bridge = game.ServerScriptService.TandemRailsServer:FindFirstChild("TestSeat", true)
local value = assert(bridge, "missing Studio seat bridge"):Invoke({args})
if type(value) == "table" then
    return game.HttpService:JSONEncode({{states={{tandem=value}}}})
end
return value
"""
        result = await self.outer.call("execute_luau", studio_id=self.outer.server, datamodel_type="Server", code=code)
        if command == "observe":
            return result
        if result not in (True, "true"):
            raise RuntimeError(f"{role}: server seat {command} failed: {result}")
        return True

    async def read_observation(self, role):
        if role in self.outer.server_roles:
            return await self.server_seat(role, "observe")
        return await super().read_observation(role)

    async def dispatch(self, role, action):
        if role in self.outer.server_roles:
            return await self.server_seat(role, "input", action)
        return await super().dispatch(role, action)

    def seat_order(self):
        outer = getattr(self, 'outer', None)
        return tuple(getattr(outer, 'participant_roles', ('Front', 'Rear', 'Cat')))

    def logical_roles(self):
        return list(getattr(self, 'roles', self.roles))

    def client_map(self):
        return getattr(self, 'clients', {role: role for role in self.logical_roles()})

    def controller(self, role):
        outer = getattr(self, 'outer', None)
        if outer is None:
            return 'agent'
        return outer.controllers.get(role)

    def has_transport(self, role):
        return role in self.client_map() or role in self.outer.server_roles

    def automated(self, role):
        return self.has_transport(role) and self.controller(role) in INPUT_CONTROLLERS

    def input_operator(self):
        for controller in ('agent', 'recorded', 'fixed-policy'):
            for role in self.seat_order():
                if self.controller(role) == controller and self.has_transport(role):
                    return role
        return None

    def shared_row(self, observed):
        for role in (*self.seat_order(), 'Spectator'):
            if role in observed:
                return observed[role]
        for row in observed.values():
            return row
        raise RuntimeError('no Studio client observation is available')

    def shared_state(self, observed):
        return self.shared_row(observed)[0]

    def actual_roles(self, observed):
        return {role: row[0].get('role') for role, row in observed.items()}

    def expected_roles(self):
        expected = {}
        for role in self.logical_roles():
            expected[role] = 'Spectator' if role == 'Spectator' else role
        return expected

    async def reset_lobby(self, observed):
        status = self.shared_state(observed).get('status')
        if status == "Choosing":
            return observed
        operator = self.input_operator()
        if operator is not None:
            await self.dispatch(operator, "JoinRider")
            await asyncio.sleep(0.15)
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if operator is not None and not await self.dispatch(operator, "ModeMenu"):
                raise RuntimeError(f"lobby reset input was not accepted by the {operator} client bridge")
            await asyncio.sleep(0.25)
            observed = await self.observe_roles()
            if self.shared_state(observed).get('status') == "Choosing":
                return observed
        raise RuntimeError(f"lobby did not return to Choosing before seat arrangement: {status}")

    async def correct_seat_once(self, role, actual, occupants):
        if role == 'Cat':
            await self.dispatch(role, 'JoinCat')
            return True
        if role == 'Front':
            if actual == 'Rear':
                await self.dispatch(role, 'Watch')
                return True
            if 'Front' not in occupants:
                await self.dispatch(role, 'JoinRider')
                return True
        elif role == 'Rear':
            if actual == 'Front':
                if 'Rear' not in occupants:
                    await self.dispatch(role, 'Swap')
                    return True
            elif 'Rear' not in occupants:
                await self.dispatch(role, 'JoinRider')
                if 'Front' not in occupants:
                    await self.dispatch(role, 'Swap')
                return True
        return False

    async def arrange_seats(self):
        participants = self.seat_order()
        expected = self.expected_roles()
        observed = await self.observe_roles()
        roles = self.actual_roles(observed)
        if any(roles.get(role) != wanted for role, wanted in expected.items()):
            for role in participants:
                if self.automated(role):
                    await self.dispatch(role, 'Watch')
            await asyncio.sleep(0.2)

        manual = any(self.controller(role) == "human" for role in participants)
        deadline = time.monotonic() + (180 if manual else 8)
        while time.monotonic() < deadline:
            observed = await self.observe_roles()
            roles = self.actual_roles(observed)
            if all(roles.get(role) == wanted for role, wanted in expected.items()):
                break
            occupants = {actual for actual in roles.values() if actual in participants}
            for role in participants:
                if self.automated(role) and roles.get(role) != role:
                    if await self.correct_seat_once(role, roles.get(role), occupants):
                        break
            await asyncio.sleep(0.2)
        else:
            raise RuntimeError(f"clients did not take the expected seats: {roles}")

        operator = self.input_operator()
        deadline = time.monotonic() + 8
        rotation = None
        while time.monotonic() < deadline:
            rotation = self.shared_state(observed).get('rotation') or 0
            if rotation == 0:
                break
            if operator is not None and not await self.dispatch(operator, 'ToggleRotation'):
                raise RuntimeError(f"rotation reset input was not accepted by the {operator} client bridge")
            await asyncio.sleep(0.2)
            observed = await self.observe_roles()
        else:
            raise RuntimeError(f"seat rotation did not reset to fixed roles: {rotation}")

        deadline = time.monotonic() + 8
        opponent = ""
        target = 'CPU' if self.controller('Cat') == 'cpu' else self.trial['opponent']
        while time.monotonic() < deadline:
            opponent = self.shared_state(observed).get('opponent')
            if opponent == target:
                return observed
            if operator is not None and not await self.dispatch(operator, 'NextOpponent'):
                raise RuntimeError(f"opponent selection input was not accepted by the {operator} client bridge")
            await asyncio.sleep(0.2)
            observed = await self.observe_roles()
        raise RuntimeError(f"opponent did not become {target}: {opponent}")

    input_chain = staticmethod(_seats['input_chain'])

    def participant_client_roles(self):
        return [role for role in self.logical_roles() if role != 'Spectator']

    def time_source(self, observed):
        if 'Front' in observed:
            return observed['Front']
        for role in self.participant_client_roles():
            if role in observed:
                return observed[role]
        return self.shared_row(observed)

    async def arm_policy(self, role):
        folder = Path(__file__).parent
        policy = (folder / "policy.luau").read_text(encoding="utf-8")
        client = (folder / "client.luau").read_text(encoding="utf-8")
        profile = lua_quote(json.dumps(self.trial["players"][role], ensure_ascii=False))
        code = f"""
local start = (function()
{client}
end)()
local policy = (function()
{policy}
end)()
return start({lua_quote(role)}, game.HttpService:JSONDecode({profile}),
    {float(self.trial['offset'])}, policy, {lua_quote(self.trial['id'])}, true)
"""
        await self.execute(self.clients[role], code)

    async def run(self):
        result = await super().run()
        for role, client in self.clients.items():
            if self.controller(role) != "fixed-policy" or role in self.hosts:
                continue
            text = await self.execute(client, """
local log = game.ReplicatedStorage.PlayLog
local deadline = os.clock() + 2
while log.Value == "" and os.clock() < deadline do task.wait() end
return log.Value
""")
            if not text or (problem := json.loads(text).get("error")):
                raise RuntimeError(f"{role} fixed policy failed: {problem if text else 'no result'}")
        return result

    async def start_round(self, observed):
        status = self.shared_state(observed).get("status")
        if status == "Running":
            raise RuntimeError("studio-agent cannot attach to a round that is already running")
        observed = await self.reset_lobby(observed)
        observed = await self.arrange_seats()
        lobby_status = self.shared_state(observed).get("status")
        if lobby_status != "Choosing":
            raise RuntimeError(f"cannot start a studio agent round from status {lobby_status}")
        action = self.outer.config["variants"][self.trial["variant"]]
        for role in self.participant_client_roles():
            if self.controller(role) == "fixed-policy" and role not in self.hosts:
                await self.arm_policy(role)
        starter = None if self.controller('Front') == 'human' else self.input_operator()
        if starter is not None and not await self.dispatch(starter, action):
            raise RuntimeError(f"{action} was not accepted by the {starter} client bridge")
        statuses = {}
        if starter is None:
            print(f"Front ready: waiting for human {action}", flush=True)
        deadline = time.monotonic() + (180 if starter is None else 8)
        participants = self.participant_client_roles()
        while time.monotonic() < deadline:
            observed = await self.observe_roles()
            statuses = {role: row[0].get("status") for role, row in observed.items()}
            if all(statuses.get(role) == "Running" for role in participants):
                state, corrected, received = self.time_source(observed)
                self.sync_clock(corrected, received)
                self.last_lives = state.get("lives")
                self.last_segment = state.get("segment") or 0
                return
            await asyncio.sleep(0.1)
        if starter is None:
            raise RuntimeError(f"round did not start; a human participant must start it manually: {statuses}")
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
        front, elapsed, _ = self.shared_row(observed)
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


def session_transport(args, trial):
    song = getattr(args, "rhythm_song", None)
    context = {}
    if song:
        if song not in ("common", {"G-1": "g1", "G-2": "g2"}[trial["variant"]]):
            raise ValueError("--rhythm-song must match the variant or be common")
        context["song"] = song
    if trial["variant"] == "G-2":
        path = args.session_config.recording
        # Pre-D-pad recordings have no steering field. The common reader still
        # checks the complete context, including the selected song.
        if path:
            record = json.loads(Path(path).read_text(encoding="utf-8"))
            original = record.get("context") if isinstance(record, dict) else None
            if isinstance(original, dict) and "steering" in original:
                context["steering"] = "dpad"
        else:
            context["steering"] = "dpad"
    if context:
        trial["recordingContext"] = context
    return runpy.run_path(str(Path(__file__).with_name("rhythm_session.py")))["Exchange"](args)
