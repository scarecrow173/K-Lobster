"""Real-time AgentBridge transport and round scheduling for game adapters."""
import asyncio
import importlib.util
import json
import math
import time
from contextlib import AsyncExitStack
from pathlib import Path

import play_perception
from play_perception import StudioScreenCapture, annotate_request, parse_perceptions
from play_seat_host import lune_seat
from play_session import validate_inputs
from play_studio import connect


def load_adapter(folder):
    path = folder / 'studio_agent.py'
    if not path.is_file():
        raise ValueError(f'missing Studio adapter: {path}')
    spec = importlib.util.spec_from_file_location('game_studio_agent', path)
    adapter = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(adapter)
    return adapter


OBSERVE_CODE = """
local r=game.ReplicatedStorage
local b=r:FindFirstChild('__K_LOBSTER_AGENT')
if not b then return '{}' end
return b:Invoke('observeJSON')
"""

INPUT_CONTROLLERS = {"agent", "recorded", "fixed-policy"}
CONTROLLERS = INPUT_CONTROLLERS | {"human", "cpu"}


def finite(value):
    return type(value) in (int, float) and math.isfinite(value)


def lua_quote(value):
    return json.dumps(str(value), ensure_ascii=False)


def dispatch_code(action):
    quoted = lua_quote(action)
    return (
        "local r=game.ReplicatedStorage; local b=r:FindFirstChild('__K_LOBSTER_AGENT'); "
        "if not b then return false end; "
        f"b:Invoke('dispatch',{quoted},false); "
        f"local ok=b:Invoke('dispatch',{quoted},true); "
        f"b:Invoke('dispatch',{quoted},false); "
        "return ok"
    )


def json_object(text, label):
    try:
        value = json.loads(text)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{label} was not JSON: {str(text)[:160]!r}") from exc
    if not isinstance(value, dict):
        raise RuntimeError(f"{label} was not an object")
    return value


class RoundDriver:
    countdowns = ()
    sources = ()
    timeout = 95

    def __init__(self, outer, trial, act):
        self.outer = outer
        self.trial = trial
        self.act = act
        self.roles = list(outer.client_roles)
        self.clients = dict(zip(self.roles, outer.clients, strict=True))
        self.rules = dict(outer.seat_rules)
        self.events = []
        self.tasks = set()
        self.locks = {role: asyncio.Lock() for role in self.rules}
        self.errors = []
        self.origin = None
        self.terminal = False
        self.recording = outer.recording_rows(trial)
        self.hosts = {}
        self.perception = outer.perception

    def controller(self, role):
        return self.outer.controllers.get(role)

    async def execute(self, client, code):
        return await self.outer.call("execute_luau", studio_id=client, datamodel_type="Client", code=code)

    async def dispatch(self, role, action):
        if role == "Spectator" or self.controller(role) == "human":
            raise RuntimeError(f"refusing to inject an input into the {role} client")
        client = self.clients.get(role)
        if client is None:
            raise RuntimeError(f"{role} has no Studio client")
        result = await self.execute(client, dispatch_code(action))
        return result is True or result == "true"

    async def read_observation(self, role):
        return await self.execute(self.clients[role], OBSERVE_CODE)

    async def observe_one(self, role):
        started = time.monotonic()
        text = await self.read_observation(role)
        received = time.monotonic()
        payload = json_object(text, f"{role} observation")
        states = payload.get("states")
        state = states.get(self.state_key) if isinstance(states, dict) else None
        if not isinstance(state, dict):
            raise RuntimeError(f"{role} observation lacks the {self.state_key} state")
        elapsed = state.get("elapsed")
        if not finite(elapsed):
            raise RuntimeError(f"{role} observation lacks a finite elapsed time")
        age = max(0, state.get("snapshotAge") or 0)
        rtt = received - started
        correction = age + max(0, rtt / 2) if state.get("status") == "Running" else 0
        corrected = float(elapsed) + correction
        state = dict(state, elapsed=corrected)
        for key in self.countdowns:
            if finite(state.get(key)):
                state[key] = max(0, state[key] - correction)
        return state, corrected, received

    async def observe_roles(self):
        rows = await asyncio.gather(*(self.observe_one(role) for role in self.roles))
        return dict(zip(self.roles, rows))

    async def wait_for_bridge(self):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            try:
                await self.observe_roles()
                return
            except RuntimeError:
                await asyncio.sleep(0.25)
        raise RuntimeError("AgentBridge did not become ready on every client")

    def record(self, role, kind, value, at):
        self.events.append({"role": role, "at": at, "kind": kind, "value": value})

    async def dispatch_chain(self, role, request, action, context):
        if role in self.hosts:
            plans = {option: self.input_chain(request, option, context) for option in request["actions"]}
            chain = await self.hosts[role](choice=action, plans=plans)
        else:
            chain = self.input_chain(request, action, context)
        event_at = request["view"]["elapsed"]
        for delay, primitive in chain:
            target = self.origin + event_at + delay
            await asyncio.sleep(max(0, target - time.monotonic()))
            if self.terminal:
                return
            accepted = await self.dispatch(role, primitive)
            at = time.monotonic() - self.origin
            self.record(role, "input", primitive, at)
            if not accepted:
                self.record(role, "transportRejected", primitive, at)

    async def replay_recording(self):
        try:
            for row in self.recording:
                role = row["seat"]
                if self.controller(role) != "recorded":
                    continue
                target = self.origin + row["at"]
                await asyncio.sleep(max(0, target - time.monotonic()))
                if self.terminal:
                    return
                accepted = await self.dispatch(role, row["action"])
                at = time.monotonic() - self.origin
                self.record(role, "input", row["action"], at)
                if not accepted:
                    self.record(role, "transportRejected", row["action"], at)
        except Exception as exc:
            self.errors.append(exc)

    def submit_recording(self):
        if not any(self.controller(row["seat"]) == "recorded" for row in self.recording):
            return
        task = asyncio.create_task(self.replay_recording())
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def perceive(self, role, request):
        spec = self.outer.perceptions[role]
        if not spec.visual:
            return request
        captured = await self.perception.capture(self.outer.call, self.clients[role], role)
        at = time.monotonic() - self.origin if self.origin is not None else request["view"]["elapsed"]
        self.record(role, "perception", {"mode": spec.mode, "frame": captured.frame}, at)
        return annotate_request(request, captured, spec.mode)

    async def handle_event(self, role, request, context):
        try:
            async with self.locks[role]:
                request = await self.perceive(role, request)
                action = await asyncio.to_thread(self.act, request)
                self.record(role, "decisionInput", action, request["view"]["elapsed"])
                await self.dispatch_chain(role, request, action, context)
        except Exception as exc:
            self.errors.append(exc)

    def submit_event(self, role, request, context):
        if role not in self.rules:
            raise RuntimeError(f"{role} is not an agent seat")
        task = asyncio.create_task(self.handle_event(role, request, context))
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    def sync_clock(self, elapsed, received):
        self.origin = received - elapsed
        if self.rules:
            self.act({'event': 'clock-sync', 'elapsed': time.monotonic() - self.origin})

    async def run(self):
        await self.wait_for_bridge()
        server = getattr(self.outer, "recording_server", None) or self.outer.server
        if server:
            job = await self.outer.call("execute_luau", studio_id=server, datamodel_type="Server", code="""
local storage = game.ReplicatedStorage
local id = storage:GetAttribute("PlaytestServer") or game.HttpService:GenerateGUID(false)
storage:SetAttribute("PlaytestServer", id)
return id
""")
            for client in self.clients.values():
                if not job or await self.execute(client, """
local storage = game.ReplicatedStorage
local deadline = os.clock() + 3
while not storage:GetAttribute("PlaytestServer") and os.clock() < deadline do task.wait() end
return storage:GetAttribute("PlaytestServer")
""") != job:
                    raise RuntimeError("recording server and clients must share a Studio test")
        observed = await self.observe_roles()
        await self.start_round(observed)
        if self.origin is None:
            raise RuntimeError("studio adapter did not synchronize the round clock")
        self.submit_recording()
        deadline = time.monotonic() + self.timeout
        final = None
        while time.monotonic() < deadline:
            if self.errors:
                raise RuntimeError(f"studio agent worker failed: {self.errors[0]}") from self.errors[0]
            observed = await self.observe_roles()
            for role, host in self.hosts.items():
                if self.controller(role) != "fixed-policy":
                    continue
                view, elapsed, _ = observed[role]
                if view["status"] == "Running":
                    for _, action in await host(view=view):
                        if not await self.dispatch(role, action):
                            raise RuntimeError(f"{role} policy input rejected: {action}")
                        self.record(role, "input", action, elapsed)
            final = self.step(observed)
            if final is not None:
                self.terminal = True
                break
            await asyncio.sleep(self.outer.poll_interval)
        if final is None:
            raise RuntimeError(f"studio agent round did not finish within {self.timeout} seconds")
        pending = list(self.tasks)
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        if self.errors:
            raise RuntimeError(f"studio agent worker failed: {self.errors[0]}") from self.errors[0]
        self.events.sort(key=lambda item: item["at"])
        if getattr(self.outer, "recording_server", None):
            text = await self.outer.call("execute_luau", studio_id=server, datamodel_type="Server",
                                         code=self.read_inputs_code)
            final["acceptedInputs"] = journal_rows(json.loads(text), self.outer.participant_roles)
        return dict(final, events=self.events)


def journal_rows(entries, roles):
    if not isinstance(entries, list):
        raise ValueError("expected a server input journal")
    rows = []
    for sequence, entry in enumerate(entries, 1):
        if not isinstance(entry, dict) or entry.get("sequence") != sequence:
            raise ValueError("missing or reordered server input")
        rows.append({"at": entry.get("elapsed"), "seat": entry.get("role"), "action": entry.get("action")})
    return validate_inputs(rows, roles)


class StudioExchange:
    driver = 'agent-studio'

    def __init__(self, clients, adapter, config, poll_interval=0.03, *, controllers=None, spectator=None,
                 perceptions=None, multimodal=False, capture_root=None, server_roles=(), server=None):
        self.round_type = adapter.Driver
        self.host_driver = Path(adapter.__file__).with_name("seatHost.luau")
        declared_roles = list(adapter.Driver.roles)
        rules = dict(adapter.Driver.rules)
        if (not declared_roles or len(set(declared_roles)) != len(declared_roles)
                or declared_roles.count("Spectator") > 1
                or ("Spectator" in declared_roles and declared_roles[-1] != "Spectator")
                or not set(rules) <= set(declared_roles) - {"Spectator"}):
            raise ValueError('Studio roles must be unique, end with an optional Spectator and include every AI seat')
        participant_roles = tuple(role for role in declared_roles if role != "Spectator")
        if not participant_roles:
            raise ValueError('Studio adapter expects at least one participant seat')
        if controllers is None:
            controllers = {}
        if not isinstance(controllers, dict) or any(not isinstance(role, str) for role in controllers):
            raise ValueError('Studio controllers must be a role-to-controller mapping')
        unknown = sorted(set(controllers) - set(participant_roles))
        if unknown:
            raise ValueError(f'unknown Studio controller seats: {unknown}')
        invalid = sorted(role for role, controller in controllers.items()
                         if not isinstance(controller, str) or controller not in CONTROLLERS)
        if invalid:
            raise ValueError(f'unsupported Studio controllers for seats: {invalid}')
        self.controllers = {}
        for role in participant_roles:
            controller = controllers.get(role, 'agent' if role in rules else 'human')
            if controller == "fixed-policy" and not hasattr(adapter.Driver, "arm_policy"):
                raise ValueError(f"{role}: Studio adapter has no fixed policy")
            if controller == 'agent' and role not in rules:
                raise ValueError(f'{role} cannot be an agent seat without adapter rules')
            self.controllers[role] = controller
        validate_controllers = getattr(adapter, 'validate_controllers', None)
        if validate_controllers is not None:
            validate_controllers(self.controllers, 'studio')

        declared_spectator = "Spectator" in declared_roles
        if spectator is None:
            spectator = declared_spectator
        if type(spectator) is not bool:
            raise ValueError('Studio spectator must be boolean')
        noncpu_roles = [role for role in participant_roles if self.controllers[role] != 'cpu']
        if not noncpu_roles:
            raise ValueError('at least one Studio participant seat needs a client-capable controller')
        self.server_roles = tuple(server_roles)
        self.server = server if server_roles else None
        if server_roles:
            if not server or server in clients or not hasattr(self.round_type, "server_seat"):
                raise ValueError("server seats require a supporting adapter and a distinct --studio-server")
            if any(self.controllers.get(r) != "agent" or (perceptions or {}).get(r, "data") != "data"
                   for r in server_roles):
                raise ValueError("server seats require data agents")
            noncpu_roles = [r for r in noncpu_roles if r not in server_roles]
        self.spectator = spectator
        self.participant_roles = participant_roles
        self.client_roles = tuple(noncpu_roles + (["Spectator"] if spectator else []))
        if len(clients) != len(self.client_roles) or len(set(clients)) != len(self.client_roles):
            raise ValueError(f'studio-agent expects distinct clients in order: {list(self.client_roles)}')
        if any(not isinstance(client, str) or not client for client in clients):
            raise ValueError('studio client IDs must be non-empty strings')
        self.clients = list(clients)
        self.seat_rules = {role: text for role, text in rules.items() if self.controllers[role] == 'agent'}
        self.perceptions = parse_perceptions(perceptions, self.seat_rules, multimodal)
        if isinstance(capture_root, str) and not capture_root.strip():
            raise ValueError('Studio capture root must be a non-empty path')
        try:
            self.capture_root = Path(capture_root) if capture_root is not None else None
        except TypeError as exc:
            raise ValueError('Studio capture root must be a path') from exc
        if any(spec.visual for spec in self.perceptions.values()) and self.capture_root is None:
            raise ValueError('visual Studio perception requires a capture root')
        self.perception = (StudioScreenCapture(self.capture_root)
                           if any(spec.visual for spec in self.perceptions.values()) else None)
        self.config = config
        self.poll_interval = poll_interval
        self.sources = (Path(__file__), Path(play_perception.__file__), Path(adapter.__file__),
                        *adapter.Driver.sources)

    def recording_rows(self, trial):
        if not isinstance(trial, dict):
            raise ValueError('Studio trial must be an object')
        trial_controllers = trial.get('controllers')
        if trial_controllers is not None and trial_controllers != self.controllers:
            raise ValueError('trial controllers do not match the Studio exchange')
        rows = trial.get('recording')
        recorded = {role for role, controller in self.controllers.items() if controller == 'recorded'}
        if rows is None:
            if recorded:
                raise ValueError('recorded Studio seats require trial recording inputs')
            return []
        return validate_inputs(rows, recorded)

    def __call__(self, driver, trial, act):
        del driver
        return asyncio.run(self.run(trial, act))

    async def run(self, trial, act):
        self.recording_rows(trial)
        async with connect() as call:
            self.call = call
            try:
                async with AsyncExitStack() as stack:
                    driver = self.round_type(self, trial, act)
                    for role in self.server_roles:
                        await driver.server_seat(role, "claim")
                        stack.push_async_callback(driver.server_seat, role, "release")
                    for role in trial.get("luneSeats", ()):
                        driver.hosts[role] = await stack.enter_async_context(lune_seat(self.host_driver, trial, role))
                    return await driver.run()
            finally:
                self.call = None
