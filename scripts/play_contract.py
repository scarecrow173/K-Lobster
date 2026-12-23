"""Game-owned observation vocabulary and reusable playtest flows."""
import json
import math
import re
import shutil
from pathlib import Path


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def init(folder):
    if not (folder.parent / "phase.toml").is_file():
        raise ValueError("select an existing game; create new games with mise run game:new")
    if folder.exists():
        raise ValueError(f"{folder} already exists; never overwrite an adapter")
    config = dict(roles=["Player"], personas=["first"], offsets=[0], variants={"Example": "Example"},
                  sources=["agent.luau"], flows={
                      "smoke": dict(preset="local-direct", variant="Example", trial=0),
                      "choice": dict(preset="local-hierarchical", variant="Example", trial=0, encoding="semantic")})
    contract = dict(version=1, events={"match": dict(
        role="Player", task="match", fields={"symbol": "visible shape"},
        actions={"Circle": "select circle", "Square": "select square", "Wait": "skip"},
        question="Select the shape matching the visible symbol.")})
    folder.mkdir()
    for name, data in {"config": config, "decision": contract, "motives": {"first": "Learn by trying"},
                       "first": dict(style="First time player", reaction=0.3)}.items():
        (folder / f"{name}.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    (folder / "agent.txt").write_text(
        "Example only. Match each visible symbol to earn one point. Two points clear the round. "
        "Wait skips a turn.\n", encoding="utf-8")
    shutil.copyfile(Path(__file__).with_name("play_templates") / "agent.luau", folder / "agent.luau")
    shutil.copyfile(Path(__file__).with_name("play_templates") / "benchmark.json", folder / "benchmark.json")


def names(values):
    return bool(values) and all(isinstance(v, str) and re.fullmatch("[a-zA-Z0-9_-]+", v) for v in values)


def text(value):
    return isinstance(value, str) and bool(value.strip())


def load(folder, roles):
    spec = read(folder / "decision.json")
    events = spec.get("events")
    if spec.get("version") != 1 or not isinstance(events, dict) or not names(events):
        raise ValueError("decision.json: expected version 1 and named events")
    for name, event in events.items():
        if (not isinstance(event, dict) or event.get("role") not in roles
                or not text(event.get("question")) or not text(event.get("task"))
                or not isinstance(event.get("values", {}), dict)
                or not isinstance(event.get("fields"), dict) or not names(event["fields"])
                or not all(map(text, event["fields"].values()))
                or len(set(event["fields"].values())) != len(event["fields"])
                or not isinstance(event.get("actions"), dict) or not names(event["actions"])
                or not 2 <= len(event["actions"]) <= 26 or not all(map(text, event["actions"].values()))):
            raise ValueError(f"decision.json: invalid role, fields, task, question or actions for {name}")
        if 'windowTarget' in event and (not text(event['windowTarget']) or event['windowTarget'] not in event['fields']):
            raise ValueError(f'invalid windowTarget for {name}')
        if 'targetLabel' in event and not text(event['targetLabel']):
            raise ValueError(f'invalid targetLabel for {name}')
        for field, mapping in event.get("values", {}).items():
            if field not in event["fields"] or not isinstance(mapping, dict) or not all(map(text, mapping.values())):
                raise ValueError(f"decision.json: invalid value aliases for {name}.{field}")
    return events


def strategic_events(folder, roles):
    events = load(folder, roles)
    data = read(folder / "routing.json")
    keys = data.get("strategic") if isinstance(data, dict) else None
    if (not isinstance(keys, list) or not names(keys) or len(set(keys)) != len(keys)
            or not set(keys) < set(events) or set(data) != {"strategic"}):
        raise ValueError("routing.json: strategic must name a nonempty proper subset of decision events")
    return keys


def doctor(folder, config, presets, plan):
    roles, personas = config["roles"], config["personas"]
    if (not isinstance(roles, list) or not isinstance(personas, list) or not names(roles) or not names(personas)
            or not isinstance(config.get("flows"), dict) or not names(config["flows"])
            or not isinstance(config.get("variants"), dict) or not names(config["variants"])):
        raise ValueError("expected named roles, personas and flows")
    variants = config.get("sessionVariants", [])
    if (not isinstance(variants, list)
            or any(not isinstance(v, str) or v not in config["variants"] for v in variants)
            or len(set(variants)) != len(variants)):
        raise ValueError("sessionVariants must name known variants")
    offsets = config["offsets"]
    if not isinstance(offsets, list) or not offsets or not all(type(v) in (int, float) and math.isfinite(v) for v in offsets):
        raise ValueError("expected finite timing offsets")
    if not (folder / "agent.txt").read_text(encoding="utf-8").strip():
        raise ValueError("missing player instructions")
    motives = read(folder / "motives.json")
    for persona in personas:
        profile = read(folder / f"{persona}.json")
        if (not text(motives.get(persona)) or not text(profile.get("style"))
                or type(profile.get("reaction")) not in (float, int)
                or not math.isfinite(profile["reaction"]) or profile["reaction"] + min(offsets) < 0):
            raise ValueError(f"invalid persona or motive: {persona}")
    for path in ["agent.luau", *config["sources"]]:
        file = (folder / path).resolve()
        if not file.is_relative_to(folder.parent.resolve()) or not file.is_file():
            raise ValueError(f"missing or non-game source: {path}")
    events = load(folder, roles)
    if (folder / "routing.json").is_file():
        strategic_events(folder, roles)
    if {e["role"] for e in events.values()} != set(roles):
        raise ValueError("define at least one event per seat")
    ids = [t["id"] for t in plan(folder, config)]
    if len(ids) != len(set(ids)):
        raise ValueError("ambiguous trial IDs")
    for name, flow in config["flows"].items():
        if (not isinstance(flow, dict) or set(flow) - {"preset", "variant", "trial", "encoding"}
                or flow.get("preset") not in presets or flow.get("variant") not in config["variants"]
                or type(flow.get("trial")) is not int or not 0 <= flow["trial"] < len(ids)):
            raise ValueError(f"invalid flow {name}: check preset, variant and trial")
        brain, decision, clock, observation = presets[flow["preset"]]
        if flow.get("encoding", "raw") not in (("raw", "semantic") if decision == "choice" else ("raw",)):
            raise ValueError(f"invalid encoding for {name}")
        if observation != "data" and not (folder / "visual.py").is_file():
            raise ValueError(f"{name} requires visual.py")
        if brain == "fixed" and (config.get("driver") not in config["sources"]
                                 or not (folder / config["driver"]).is_file()):
            raise ValueError(f"{name} requires a replay driver")
        if clock == "realtime" and any("Wait" not in e["actions"] for e in events.values()):
            raise ValueError(f"{name} requires a legal Wait on deadline expiry")


def encode(events, request):
    """Rename visible facts and action effects; never inspect future state or labels."""
    spec = events.get(request["event"])
    actions = request["actions"]
    if (not spec or spec["role"] != request["role"] or not isinstance(actions, list)
            or len(actions) < 2 or len(actions) != len(set(actions)) or not set(actions) <= spec["actions"].keys()):
        raise ValueError("unexpected event, seat or candidate set")
    view = request["view"]
    observed = {}
    for field, label in spec["fields"].items():
        if field in view:
            aliases = spec.get("values", {}).get(field, {})
            value = view[field]
            observed[label] = aliases.get(value, value) if isinstance(value, str) else value
    if not observed:
        raise ValueError(f"no declared observations for {request['event']}")
    labels = {f"option{i}": action for i, action in enumerate(actions, 1)}
    criteria = {k: spec['actions'][v] for k, v in labels.items()}
    windows = request.get('actionWindows', {})
    if not isinstance(windows, dict) or not windows.keys() <= set(actions):
        raise ValueError('invalid action windows')
    target = None
    if 'windowTarget' in spec:
        target = view.get(spec['windowTarget'])
        if not windows or type(target) not in (int, float) or not math.isfinite(target):
            raise ValueError('missing or invalid window target')
    for key, action in labels.items():
        if action in windows:
            w = windows[action]
            if not isinstance(w, dict) or any(type(w.get(k)) not in (int,float) or not math.isfinite(w[k]) or w[k] < 0 for k in ('start','duration')) or not w['duration']:
                raise ValueError('invalid action timing')
            start = w['start']
            end = start + w['duration']
            if target is None:
                criteria[key] += f' (active [{start:.3f}, {end:.3f}) s)'
            else:
                label = spec.get('targetLabel', 'target')
                def relative(value):
                    direction = 'before' if value <= target else 'after'
                    return f'{abs(value-target)*1000:.0f} ms {direction} {label}'
                criteria[key] += f': starts {relative(start)}, ends {relative(end)}'
    return dict(role=request["role"], event=spec["task"], view=observed, actions=list(labels), semantic=True,
                question=spec["question"], criteria=criteria), labels


def describe(request, strategy):
    def display(value):
        return json.dumps(value, ensure_ascii=False) if isinstance(value, (dict, list)) else str(value)

    facts = "\n".join(f"{label}: {display(value)}" for label, value in request["view"].items())
    return f"Role: {request['role']}\nGoal: {display(strategy)}\nTask: {request['event']}\n{facts}"


def semantic_scorer(events, score):
    def classify(rules, strategy, request):
        encoded, labels = encode(events, request)
        probs = score("", strategy, encoded)
        if set(probs) != labels.keys():
            raise ValueError("model returned different candidates")
        return {action: probs[key] for key, action in labels.items()}
    return classify
