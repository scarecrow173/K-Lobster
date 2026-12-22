"""Real-time AgentBridge transport and round scheduling for game adapters."""
import asyncio
import importlib.util
import json
import math
import time
from pathlib import Path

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
        self.clients = dict(zip(self.roles, outer.clients, strict=True))
        self.events = []
        self.tasks = set()
        self.locks = {role: asyncio.Lock() for role in self.rules}
        self.errors = []
        self.origin = None
        self.terminal = False

    async def execute(self, client, code):
        return await self.outer.call("execute_luau", studio_id=client, datamodel_type="Client", code=code)

    async def dispatch(self, role, action):
        result = await self.execute(self.clients[role], dispatch_code(action))
        return result is True or result == "true"

    async def observe_one(self, role):
        started = time.monotonic()
        text = await self.execute(self.clients[role], OBSERVE_CODE)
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
        correction = age + max(0, rtt / 2)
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

    async def handle_event(self, role, request, context):
        try:
            async with self.locks[role]:
                action = await asyncio.to_thread(self.act, request)
                self.record(role, "decisionInput", action, request["view"]["elapsed"])
                await self.dispatch_chain(role, request, action, context)
        except Exception as exc:
            self.errors.append(exc)

    def submit_event(self, role, request, context):
        task = asyncio.create_task(self.handle_event(role, request, context))
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    def sync_clock(self, elapsed, received):
        self.origin = received - elapsed
        self.act({'event': 'clock-sync', 'elapsed': time.monotonic() - self.origin})

    async def run(self):
        await self.wait_for_bridge()
        observed = await self.observe_roles()
        await self.start_round(observed)
        deadline = time.monotonic() + self.timeout
        final = None
        while time.monotonic() < deadline:
            if self.errors:
                raise RuntimeError(f"studio agent worker failed: {self.errors[0]}") from self.errors[0]
            observed = await self.observe_roles()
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
        return dict(final, events=self.events)


class StudioExchange:
    driver = 'agent-studio'

    def __init__(self, clients, adapter, config, poll_interval=0.03):
        self.round_type = adapter.Driver
        roles = adapter.Driver.roles
        self.seat_rules = adapter.Driver.rules
        if not self.seat_rules or not set(self.seat_rules) <= set(roles) or len(set(roles)) != len(roles):
            raise ValueError('Studio roles must be unique and include every AI seat')
        if len(clients) != len(roles) or len(set(clients)) != len(roles):
            raise ValueError(f'studio-agent expects distinct clients in order: {roles}')
        self.clients = clients
        self.config = config
        self.poll_interval = poll_interval
        self.sources = (Path(__file__), Path(adapter.__file__), *adapter.Driver.sources)

    def __call__(self, driver, trial, act):
        del driver
        return asyncio.run(self.run(trial, act))

    async def run(self, trial, act):
        async with connect() as call:
            self.call = call
            try:
                return await self.round_type(self, trial, act).run()
            finally:
                self.call = None
