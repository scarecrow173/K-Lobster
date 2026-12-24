"""Resolve one match before opening clients, inference or recording."""
import json
import math
import re
from dataclasses import asdict, dataclass
from pathlib import Path

from play_contract import read
from play_perception import SeatPerception
from play_experience import normalize_mode, uses_memory
from play_observers import OBSERVER_NAMES, observe, write_json


@dataclass(frozen=True)
class Seat:
    controller: str
    persona: str | None = None
    host: str | None = None
    experience: str = "none"
    profile: str | None = None
    perception: SeatPerception = SeatPerception()

    def __post_init__(self):
        object.__setattr__(self, "experience", normalize_mode(self.experience))


@dataclass(frozen=True)
class SessionConfig:
    runtime: str
    clock: str
    seats: dict[str, Seat]
    observers: tuple[str, ...]
    brain: str | None = None
    decision: str | None = None
    observation: str | None = None
    experience: str = "none"
    recording: str | None = None

    def __post_init__(self):
        object.__setattr__(self, "experience", normalize_mode(self.experience))

    @property
    def controllers(self):
        return {role: seat.controller for role, seat in self.seats.items()}

    @property
    def seat_experiences(self):
        return {role: seat.experience for role, seat in self.seats.items() if seat.controller == "agent"}

    @classmethod
    def parse(cls, data):
        def fields(obj, allowed):
            if not isinstance(obj, dict) or obj.keys() - allowed:
                raise ValueError(f"expected an object with fields {sorted(allowed)}")

        fields(data, {"runtime", "clock", "seats", "observers", "agent", "recording"})
        runtime, clock = data.get("runtime"), data.get("clock")
        if runtime not in ("studio", "lune"):
            raise ValueError("runtime must be studio or lune")
        seats = {}
        experience_overrides = {}
        if not isinstance(data.get("seats"), dict) or not data["seats"]:
            raise ValueError("provide a non-empty seats object")
        for role, spec in data["seats"].items():
            fields(spec, {"controller", "persona", "host", "experience", "profile", "perception", "multimodal"})
            controller, persona = spec.get("controller"), spec.get("persona")
            if controller not in ("agent", "human", "cpu", "fixed-policy", "recorded"):
                raise ValueError(f"{role}: unknown controller")
            if controller == "human" and runtime != "studio":
                raise ValueError(f"{role}: {controller} unavailable in {runtime}")
            if persona is not None and (controller not in ("agent", "fixed-policy")
                                        or not isinstance(persona, str) or not re.fullmatch("[A-Za-z0-9_-]+", persona)):
                raise ValueError(f"{role}: invalid persona")
            hosts = {
                "human": ("studio-client",),
                "cpu": ("studio-server", "studio-client"),
                "fixed-policy": ("studio-client", "lune"),
                "agent": ("external", "lune", "studio-server"),
                "recorded": ("external",),
            }[controller] if runtime == "studio" else ("lune",)
            host = spec.get("host", hosts[0])
            if host not in hosts:
                raise ValueError(f"{role}: {controller} in {runtime} requires host in {hosts}")
            override = normalize_mode(spec["experience"]) if "experience" in spec else None
            if override is not None and controller != "agent" and uses_memory(override):
                raise ValueError(f"{role}: experience requires an agent controller")
            experience_overrides[role] = override
            profile = spec.get("profile")
            if profile is not None and (not isinstance(profile, str) or not re.fullmatch("[A-Za-z0-9_-]+", profile)):
                raise ValueError(f"{role}: invalid experience profile")
            perception = SeatPerception(spec.get("perception", "data"), spec.get("multimodal", False))
            if ("perception" in spec or "multimodal" in spec) and (runtime != "studio" or controller != "agent"):
                raise ValueError(f"{role}: perception requires a Studio agent")
            seats[role] = Seat(controller, persona, host, override or "none", profile, perception)
        controllers = [s.controller for s in seats.values()]
        ai = data.get("agent", {})
        fields(ai, {"brain", "decision", "observation", "experience"})
        if "agent" in controllers:
            brain = ai.get("brain", "local")
            decision = ai.get("decision", "hierarchical")
            observation = ai.get("observation", "data")
            if brain not in ("local", "worker") or decision not in ("direct", "hierarchical"):
                raise ValueError("invalid agent brain or decision")
            if observation not in ("data", "visual") or (observation == "visual" and (runtime != "lune" or brain != "worker")):
                raise ValueError("visual observations require a Lune worker")
            if clock not in ("paused", "realtime") or (clock == "realtime" and decision != "hierarchical"):
                raise ValueError("agents require paused or hierarchical realtime decisions")
        else:
            brain = decision = observation = None
            if ai or (runtime == "lune" and clock != "fixed"):
                raise ValueError("omit agent settings and use fixed for non-agent Lune sessions")
        if runtime == "studio" and clock != "realtime":
            raise ValueError("Studio multiplayer requires realtime")
        observers = data.get("observers", [])
        if not isinstance(observers, list) or not all(isinstance(o, str) and o in OBSERVER_NAMES for o in observers):
            raise ValueError("invalid observers")
        if len(set(observers)) != len(observers) or ("assessment" in observers and not brain):
            raise ValueError("duplicate observer or assessment without agents")
        if ("spectator" in observers and runtime != "studio") or ("video-capture" in observers and "spectator" not in observers):
            raise ValueError("video requires a Studio spectator")
        recording = data.get("recording")
        if ("recorded" in controllers) != bool(recording) or (recording is not None and not isinstance(recording, str)):
            raise ValueError("supply a recording path only for recorded seats")
        experience = normalize_mode(ai.get("experience", False))
        seats = {role: Seat(seat.controller, seat.persona, seat.host,
                            experience_overrides[role] if experience_overrides[role] is not None
                            else experience if seat.controller == "agent" else "none", seat.profile, seat.perception)
                 for role, seat in seats.items()}
        for role, seat in seats.items():
            if seat.perception.visual and seat.host == "studio-server":
                raise ValueError(f"{role}: screen perception requires a Studio client")
            if seat.perception.visual and brain != "worker":
                raise ValueError(f"{role}: Studio screens require a multimodal Worker")
            if seat.perception.mode == "screen" and uses_memory(seat.experience):
                raise ValueError(f"{role}: structured experience requires data or screen-data")
            if seat.profile and seat.experience not in ("persistent", "fork"):
                raise ValueError(f"{role}: profiles require persistent or fork experience")
        if observation == "visual" and any(uses_memory(seat.experience) for seat in seats.values()):
            raise ValueError("experience requires data observations")
        return cls(runtime, clock, seats, tuple(observers), brain, decision, observation, experience, recording)

    def configure(self, args):
        args.mode = "studio-agent" if self.runtime == "studio" else "agent"
        args.brain = self.brain
        args.clock = self.clock
        args.decision = "choice" if self.decision == "hierarchical" else self.decision
        args.observation = ("image" if self.decision == "direct" else "mixed") if self.observation == "visual" else "data"
        args.experience = self.experience
        args.seat_experiences = self.seat_experiences
        args.session_config = self


def read_inputs(path, trial, roles):
    record = read(Path(path))
    if not isinstance(record, dict) or record.get("variant") != trial["variant"] or record.get("opponent") != trial.get("opponent"):
        raise ValueError("recording variant or opponent mismatch")
    if record.get("context") != trial.get("recordingContext"):
        raise ValueError("recording context mismatch: select the same content as the original run")
    return validate_inputs(record.get("inputs"), roles)


def validate_inputs(rows, roles):
    if not isinstance(rows, list):
        raise ValueError("recording requires inputs")
    previous = 0
    for row in rows:
        at = row.get("at") if isinstance(row, dict) else None
        if (type(at) not in (float, int) or not math.isfinite(at) or at < previous
                or set(row) != {"at", "seat", "action"} or not isinstance(row["seat"], str)
                or row["seat"] not in roles or not isinstance(row.get("action"), str)
                or not re.fullmatch("[A-Za-z0-9_-]+", row["action"])):
            raise ValueError("invalid or out-of-order recording input")
        previous = at
    return rows


class PlaySession:
    def __init__(self, config, exchange):
        self.config = config
        self.exchange = exchange

    def play(self, folder, root, trial, act):
        with observe(folder.parent.name, root, trial, self.config.observers) as finish:
            result = self.exchange(folder / "agent.luau", trial, act)
            finish(result)
            result.pop("acceptedInputs", None)
        if "metrics" in self.config.observers:
            write_json(root / "metrics.json", {k: v for k, v in result.items() if type(v) in (bool, int, float)})
        return result

    def run_fixed(self, folder, out, trial):
        def unexpected(request):
            raise ValueError(f"unexpected inference request: {request.get('role')}")

        root = out / "session" / trial["id"]
        root.mkdir(parents=True, exist_ok=False)
        (root / "session.json").write_text(json.dumps(asdict(self.config), indent=2), encoding="utf-8")
        result = self.play(folder, root, trial, unexpected)
        (root / "result.json").write_text(json.dumps(result, indent=2), encoding="utf-8")
        print(root, result["score"], result["clear"])
