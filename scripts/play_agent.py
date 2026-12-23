"""Local model calls for one seat at a time. No policy or cross-seat conversation."""
import copy
import hashlib
import importlib.util
import json
import math
import os
import runpy
import time
from threading import Lock
from play_perception import StudioScreenCapture, model_input, visual_input
from contextlib import ExitStack
from dataclasses import asdict
from functools import partial
from http.client import HTTPConnection
from pathlib import Path

import play_choice
import play_contract
import play_decider
import play_experience
import play_nanojev
import play_openjev
import play_worker
from play_feedback import auto_note, basic_note, replay_notes
from play_session import PlaySession, Seat, SessionConfig


def obj(**fields):
    return dict(type="object", properties=fields, required=list(fields), additionalProperties=False)


def validate(value, schema):
    kind = schema["type"]
    if kind == "object":
        fields = schema["properties"]
        if not isinstance(value, dict) or value.keys() != fields.keys():
            raise ValueError("model response has missing or unexpected fields")
        for key, sub in fields.items():
            validate(value[key], sub)
    elif kind == "integer":
        if type(value) is not int or not schema["minimum"] <= value <= schema["maximum"]:
            raise ValueError(f"invalid rating or evidence index: {value!r}")
    elif kind == "string":
        if not isinstance(value, str) or not value.strip() or value not in schema.get("enum", [value]):
            raise ValueError(f"invalid text or action: {value!r}")
    else:
        raise ValueError(kind)


TEXT = {"type": "string"}

INTENT_PROMPT = ('Plan for your next tradeoff as this player. Give one short English conditional intention: if a situation arises, what outcome will you seek and why? Honor the motive, account for recent outcomes and partner cues when present. Do not name actions, buttons or unseen options. Return JSON intent.\n')


def plan_intent(model, rules, role, motive, current=None, recent=(), experience=None):
    data = dict(role=role, motive=motive, current=current, recent=list(recent))
    if experience is not None:
        data['experience'] = experience
    prompt = INTENT_PROMPT
    if experience and experience.get("reflection"):
        prompt += "Apply the prior reflection only if relevant to the next tradeoff. "
    return model.ask(prompt + rules, data, obj(intent=TEXT), 512 if experience is not None else 128)['intent']


class LocalModel:
    def __init__(self, port, model):
        self.port = port
        self.model = model

    def describe(self):
        props = self.properties()
        return dict(weights=Path(props["model_path"]).name, build=props["build_info"])

    def properties(self):
        conn = HTTPConnection("127.0.0.1", self.port, timeout=10)
        try:
            conn.request("GET", "/props")
            response = conn.getresponse()
            if response.status != 200:
                raise RuntimeError(f"model properties HTTP {response.status}")
            return json.loads(response.read())
        finally:
            conn.close()

    def ask(self, system, data, schema, limit, temperature=0):
        return self.complete(system, data, schema, limit, temperature)[0]

    def complete(self, system, data, schema, limit, temperature=0):
        messages = [dict(role="system", content=system),
                    dict(role="user", content=json.dumps(data, ensure_ascii=False, separators=(",", ":")))]
        body = dict(model=self.model, messages=messages, temperature=temperature, max_tokens=limit,
                    chat_template_kwargs={"enable_thinking": False},
                    response_format=dict(type="json_schema", json_schema=dict(name="answer", strict=True, schema=schema)))
        conn = HTTPConnection("127.0.0.1", self.port, timeout=120)
        try:
            conn.request("POST", "/v1/chat/completions", json.dumps(body), {"Content-Type": "application/json"})
            response = conn.getresponse()
            raw = response.read()
            if response.status != 200:
                raise RuntimeError(f"local inference HTTP {response.status}: {raw[:400]!r}")
            reply = json.loads(raw)
            choice = reply["choices"][0]
            if choice["finish_reason"] != "stop" or reply.get("truncated"):
                raise ValueError("incomplete inference; check model context and token budget")
            value = json.loads(choice["message"]["content"])
            validate(value, schema)
            return value, reply
        finally:
            conn.close()


class WorkerModel:
    def __init__(self, box):
        self.box = box
        self.lock = Lock()

    def ask(self, system, data, schema, limit, temperature=0):
        with self.lock:
            answer = self.box.ask(system, data, schema, limit, temperature)
        validate(answer, schema)
        return answer


def worker_brief(path, role, observation="data"):
    command = f'python scripts/play_worker.py "{path.as_posix()}"'
    visual = "" if observation == "data" else """
For every gameplay or strategy request with an image, OPEN that exact PNG using view_image
before replying. It shows your seat in the configured runtime. You may inspect
only those provided images, including your own referenced images during assessment.
Answer only the supplied questions. The harness runs any local classifiers.
"""
    return f"""Play as the {role} seat in this ongoing local game until done, then report via worker_done.
You are a player, not a developer. Read only your own questions using this command from the repository root:
{command}
Each question has a unique id. Choose every answer yourself from your observations and persona.
Do not automate choices, inspect files or code, ask another model, communicate outside the game,
launch other workers, run tests, open Studio or edit the repository. {visual}
For an action reply run this with the actual id, action and short Japanese public intent:
{command} ID ACTION "INTENT"
For a strategy or post-game assessment reply use the exact JSON object requested by schema:
{command} ID 'JSON'
Use Git Bash single quotes around JSON, not an extra wrapper. All numeric evidence ids are 1-based.
Each reply waits for your next question. Use a long timeout and read the same process output if backgrounded.
Never resend a response on timeout. After the first question, action requests show only id and current.
Continue through the post-game evaluation, even on a loss. Use only actual own-seat evidence.
When done=true, report your experience, outcome and any problems. failed=true means interrupted, not completion.
On error report it rather than inventing results.
"""


def seat(trial, role):
    return dict(role=role, persona=trial["team"][role], style=trial["players"][role]["style"],
                motive=trial["players"][role]["motive"],
                reaction=trial["players"][role]["reaction"] + trial["offset"], mode=trial["variant"])


def experience_request(args):
    if getattr(args, 'scenario', None):
        for var in ('KL_EXPERIENCE', 'KL_MANUAL', 'KL_READING', 'KL_ATTENTION_LOSS', 'KL_MOTOR_LOSS', 'KL_LOSS_SEED'):
            if var in os.environ:
                raise ValueError(var + ' conflicts with --scenario')
        if (args.brain, args.decision, args.clock, args.observation) != ('local', 'direct', 'paused', 'data'):
            raise ValueError('--scenario requires the local-direct preset')
        if args.baseline or args.resume_from or args.defer_assessment:
            raise ValueError('--scenario does not support baseline, resume or deferred assessment')
        return "session", None
    configured = getattr(args, "experience", None)
    if configured is None:
        configured = os.environ.get("KL_EXPERIENCE") == "1"
    default = play_experience.normalize_mode(configured)
    overrides = getattr(args, "seat_experiences", None)
    if overrides is not None:
        if not isinstance(overrides, dict) or not all(isinstance(role, str) for role in overrides):
            raise ValueError("seat experience overrides expect role names")
        overrides = {role: play_experience.normalize_mode(mode) for role, mode in overrides.items()}
    enabled = play_experience.uses_memory(default) or any(play_experience.uses_memory(mode) for mode in (overrides or {}).values())
    if not enabled:
        return default, overrides
    if args.brain not in ("local", "worker") or args.observation != "data" or args.decision not in ("direct", "choice"):
        raise ValueError("experience requires a local or Worker brain, data observations and direct or choice decisions")
    if args.decision == "direct" and args.clock != "paused":
        raise ValueError("experience requires a paused clock for direct decisions")
    if args.decision == "choice" and args.clock not in ("paused", "realtime"):
        raise ValueError("experience requires a paused or realtime clock for choice decisions")
    if args.baseline or args.resume_from or args.defer_assessment:
        raise ValueError("experience does not support baseline, resume or deferred assessment")
    return default, overrides


def experience_modes(args, roles):
    default, overrides = experience_request(args)
    return play_experience.parse_modes(default, roles, overrides)


def experience_enabled(args):
    default, overrides = experience_request(args)
    return play_experience.uses_memory(default) or any(play_experience.uses_memory(mode) for mode in (overrides or {}).values())


def copy_seat_experience(memory):
    clone = play_experience.SeatExperience(memory.model, memory.rules, copy.deepcopy(memory.player),
                                           episode_limit=memory.episode_limit)
    clone.state = copy.deepcopy(memory.state)
    clone.episodes = copy.deepcopy(memory.episodes)
    clone.revision = memory.revision
    clone.initialized = memory.initialized
    clone.seen_lives = memory.seen_lives
    return clone


def experience_prepare(experiences, snapshots):
    def prepare(role, perceived):
        memory = experiences.get(role)
        if memory is None:
            return None
        snapshots[role] = memory.snapshot()
        if perceived is None:
            return None
        clone = copy_seat_experience(memory)

        def worker_prep():
            entry = clone.prepare(perceived)
            snapshots[role] = clone.snapshot()
            return dict(entry=entry, state=copy.deepcopy(clone.state), seenLives=clone.seen_lives,
                        revisionCount=clone.revision, initialized=clone.initialized)

        return worker_prep

    return prepare


def persona_scores(model, rules, motive, request, experience=None):
    """Encode a discrete model selection as one-hot weights, not calibrated confidence."""
    options = request["actions"]
    data = dict(role=request["role"], observation=request["view"],
                options={a: request["criteria"][a] for a in options}, motive=motive)
    if experience is not None:
        data["experience"] = experience
    prompt = (rules + "\nAct as this individual player. Follow their motive in the original language. "
              "Compare the consequences in the current offers. Decide which option best matches "
              "this player, considering their partner. Return only the action.")
    schema = obj(action=dict(type="string", enum=options))
    if request["view"].get("preference"):
        own_view = dict(request["view"])
        advice = own_view.pop("preference")
        independent = dict(data, observation=own_view)
        if experience is not None:
            independent["experience"] = {k: experience[k] for k in ("reflection", "knowledge") if k in experience}
        first = model.ask(rules + "\nChoose independently from the available options according to your motive.",
                          independent, schema, 64)
        data = dict(independent, ownChoice=first["action"], partnerRecommendation=advice,
                    partnerTrust=(experience or {}).get("partnerTrust") or "unknown")
        prompt = (rules + "\nReconsider your own choice as this player. The recommendation is advice, not a command. "
                  "If the partner has been unreliable, rely on your own judgment. If reliable, give their advice "
                  "more weight. With unknown trust, prioritize your own motive. Return your final choice.")
    answer = model.ask(prompt, data, schema, 64)
    return {action: float(action == answer["action"]) for action in options}


def screen_scores(model, rules, strategy, request):
    options = request["actions"]
    answer = model.ask("Open the supplied frame with view_image and choose one legal action.\n" + rules,
                       dict(strategy=strategy, current=model_input(request)),
                       obj(action=dict(type="string", enum=options), intent=TEXT), 128)
    return {option: float(option == answer["action"]) for option in options}


def load_visual(folder):
    source = folder / "visual.py"
    if not source.is_file():
        raise ValueError(f"visual presets require {source}")
    spec = importlib.util.spec_from_file_location("game_visual", source)
    adapter = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(adapter)
    return adapter


def decide(model, rules, trial, request, history, image=None, experience=None, manual_mode=False):
    role = request["role"]
    options = request["actions"]
    if (not isinstance(options, list) or not options or not all(isinstance(x, str) for x in options)
            or not math.isfinite(request["view"]["elapsed"])):
        raise ValueError("invalid game request")
    hint = "consider visible events" if manual_mode else "consider your partner's signals"
    prompt = ("Play only your assigned seat. Choose ONE available action now, including waiting if useful. "
              f"Follow your persona, interpret your own cues, {hint}, "
              "previous outcomes, risk and displayed rewards. No other player state is available. "
              "Return JSON action and a short public intent (one Japanese phrase, no reasoning).\n" + rules)
    recent = [dict(view=t["view"], event=t["event"], action=t["action"]) for t in history[-4:]]
    if image:
        prompt += "\nRead the attached frame with view_image. Your observation is the image, not a text state."
        recent = [dict(action=t["action"], intent=t["intent"]) for t in history[-4:]]
    data = dict(player=seat(trial, role), recent=recent,
                current=visual_input(request, image, False) if image else request)
    if experience is not None:
        data["experience"] = experience
    start = time.monotonic()
    answer = model.ask(prompt, data, obj(action=dict(type="string", enum=options), intent=TEXT), 128, temperature=0.6)
    turn = dict(**request, **answer, inferenceSeconds=round(time.monotonic() - start, 3))
    if experience is not None:
        turn["experience"] = experience
    return turn


DIMENSIONS = {
    "goalsRules": "目標とルールの明確さ", "challengeFit": "自分に合った難易度",
    "progressFeedback": "進捗の伝わりやすさ", "easeOfControl": "操作のしやすさ",
    "autonomy": "選択の自由", "mastery": "上達の実感", "curiosity": "好奇心",
    "meaning": "行動の意味", "immersion": "没入感", "cognitive": "考える負荷",
    "decision": "決断の難しさ", "emotional": "感情的な負荷",
}


def assess(model, rules, player, turns, outcome):
    evidence = [dict(id=i, event=t["event"], view=t["view"], options=t["actions"], action=t["action"],
                     missedDeadline=t.get("missedDeadline", False),
                     nextLives=(turns[i]["view"] if i < len(turns) else outcome).get("lives"))
                for i, t in enumerate(turns, 1)]
    data = dict(player=player, trajectory=evidence, outcome=outcome)
    for item, turn in zip(evidence, turns):
        if turn.get("perception") == "screen":
            for key in ("view", "event", "nextLives"):
                item.pop(key)
        if "frame" in turn:
            item["frame"] = turn["frame"]
    prompt = ("この席のペルソナとして、自席の記録だけを根拠に日本語で評価。実際の画面や人の感情は推測しない。"
              "missedDeadline=trueは時間切れで、プレイヤーが選んだ待機ではない。"
              "scoreは1（低い）〜5（高い）。turnは根拠となる自席のid。commentはその場の行動に即した短い感想。\n" + rules)
    rating = obj(turn=dict(type="integer", minimum=1, maximum=len(turns)),
                 comment=TEXT, score=dict(type="integer", minimum=1, maximum=5))
    overall = model.ask(prompt + "\nこの体験をまた遊びたいか総合的に評価。", data, rating, 256)
    axes = {}
    # Ask for evidence before scoring. Keep the overall judgment out of both batches.
    for start in (0, 6):
        batch = dict(list(DIMENSIONS.items())[start:start + 6])
        anchors = model.ask("各評価軸の根拠に最も適した局面のidを選ぶ。軌跡全体を読み、"
                             "選択、結果、状況の変化など各軸に関連する出来事を探す。",
                            dict(**data, axes=batch), obj(**dict.fromkeys(batch, rating["properties"]["turn"])), 128)
        examples = {k: evidence[i - 1] for k, i in anchors.items()}
        scores = model.ask(prompt + "\n各軸のexampleにある操作名と状況を引用して評価。負荷は強いほど高い。"
                            "根拠が薄ければ不明と明記。結果を自分の操作だけに帰さない。",
                           dict(player=player, axes=batch, example=examples, outcome=outcome),
                           obj(**dict.fromkeys(batch, obj(comment=TEXT, score=rating["properties"]["score"]))), 1600)
        axes.update({k: dict(turn=anchors[k], **v) for k, v in scores.items()})
    target = model.ask("この席の改善目標を一つ選び、次回検証できる変更案を日本語で短く書く。指定の軸名を使う。",
                       dict(player=player, ratings=axes, labels=DIMENSIONS),
                       obj(axis=dict(type="string", enum=list(DIMENSIONS)),
                           direction=dict(type="string", enum=["increase", "decrease"]), suggestion=TEXT), 256)
    return dict(player=player, overall=overall, dimensions=axes, target=target)


def write(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False), encoding="utf-8")
    temp.replace(path)


def compare(before, after):
    if before["player"] != after["player"]:
        raise ValueError("different seat or persona")
    target = before["target"]
    axis = target["axis"]
    delta = after["dimensions"][axis]["score"] - before["dimensions"][axis]["score"]
    preference = after["overall"]["score"] - before["overall"]["score"]
    improved = delta > 0 if target["direction"] == "increase" else delta < 0
    return dict(target=target, delta=delta, preferenceDelta=preference, accepted=improved and preference > 0)


def check_baseline(report, identity):
    if report["identity"] != identity or set(report["seats"]) != set(identity["trial"]["team"]):
        raise ValueError("unmatched agent baseline")
    for role, item in report["seats"].items():
        if item["player"] != seat(identity["trial"], role) or set(item["dimensions"]) != set(DIMENSIONS):
            raise ValueError("incomplete baseline")
        for rating in [item["overall"], *item["dimensions"].values()]:
            validate(rating, obj(turn=dict(type="integer", minimum=1, maximum=report["turns"][role]),
                                 comment=TEXT, score=dict(type="integer", minimum=1, maximum=5)))
        validate(item["target"], obj(axis=dict(type="string", enum=list(DIMENSIONS)),
                                     direction=dict(type="string", enum=["increase", "decrease"]), suggestion=TEXT))


def run_agent(args, folder, trial, out, exchange):
    with ExitStack() as stack:
        return run_session(args, folder, trial, out, exchange, stack)


def run_session(args, folder, trial, out, exchange, stack, experience_round=1, experience_seed=None, practice=None,
                profile_root=None):
    experience_default, _ = experience_request(args)
    modes = experience_modes(args, trial["team"])
    experience = any(play_experience.uses_memory(mode) for mode in modes.values())
    config_session = getattr(args, "session_config", None)
    if config_session is None:
        studio = getattr(exchange, "driver", None) in ("agent-studio", "agent-live")
        config_session = SessionConfig(
            "studio" if studio else "lune", args.clock,
            {role: Seat("agent", persona, experience=modes[role]) for role, persona in trial["team"].items()},
            ("assessment", "spectator") if studio else ("assessment",), args.brain,
            "hierarchical" if args.decision == "choice" else "direct",
            "data" if args.observation == "data" else "visual", experience_default)
    screens = {role for role, spec in config_session.seats.items() if spec.perception.visual}
    if screens:
        exchange.perception = StudioScreenCapture(out / "agent" / trial["id"])
    only_screens = bool(screens) and screens == set(trial["team"])
    if profile_root is None:
        profile_root = out.parent / "profiles" / getattr(exchange, "profile_group", "")
    profile_paths = {}
    for role, spec in config_session.seats.items():
        if spec.experience not in ("persistent", "fork"):
            continue
        name = spec.profile or trial["team"][role]
        path = profile_root / name / f"{role}.json"
        profile_paths[role] = path
        if experience_round == 1:
            if path.exists():
                saved = play_contract.read(path)
                if saved.get("persona") != trial["team"][role] or saved.get("role") != role:
                    raise ValueError(f"{role}: profile persona or seat mismatch")
                experience_seed = dict(experience_seed or {}, **{role: saved["memory"]})
            elif spec.experience == "fork":
                raise ValueError(f"{role}: missing fork source {path}")
    session = PlaySession(config_session, exchange)
    root = out / "agent" / trial["id"]
    rules = getattr(exchange, "rules", None) or (folder / "agent.txt").read_text(encoding="utf-8")
    manual = os.getenv('KL_MANUAL')
    reading = os.getenv('KL_READING', 'read')
    if manual is not None:
        if (args.brain, args.decision, args.clock, args.observation) != ('local', 'direct', 'paused', 'data'):
            raise ValueError('KL_MANUAL requires local brain, direct decisions, paused clock and data observations')
        if args.baseline or args.resume_from or args.defer_assessment:
            raise ValueError('KL_MANUAL does not support baseline, resume or deferred assessment')
        if os.environ.get('KL_EXPERIENCE') != '1':
            raise ValueError('KL_MANUAL requires KL_EXPERIENCE=1')
        if manual not in tuple(f'L{i}' for i in range(5)):
            raise ValueError('KL_MANUAL must be one of L0-L4')
        if reading not in ('read', 'skip'):
            raise ValueError('KL_READING supports only read or skip')
        guide = play_contract.read(folder / 'manual.json')
        levels = guide.get('levels') if isinstance(guide, dict) else None
        if (not isinstance(guide, dict) or not play_contract.text(guide.get('objective'))
                or not isinstance(levels, dict) or not levels
                or any(key not in tuple(f'L{i}' for i in range(5)) or (value != '' if key == 'L0' else not play_contract.text(value))
                       for key, value in levels.items())
                or manual not in levels):
            raise ValueError('manual.json: expected a text objective and text L0-L4 levels')
        rules = guide['objective'] + '\n' + (levels[manual] if reading == 'read' else '')
    elif 'KL_READING' in os.environ:
        raise ValueError('KL_READING requires KL_MANUAL')
    scenario = getattr(args, 'scenario', None)
    seats_spec = None
    rules_by_role = getattr(exchange, "seat_rules", None)
    seat_source = folder / "seat_rules.py"
    if rules_by_role is None and not manual and not scenario and seat_source.is_file():
        rules_by_role = runpy.run_path(str(seat_source))["RULES"]
    scenario_seed = None
    if scenario is not None:
        catalog = play_contract.read(folder / 'scenarios.json')
        profiles = catalog.get('profiles') if isinstance(catalog, dict) else None
        entries = catalog.get('scenarios') if isinstance(catalog, dict) else None
        spec = entries.get(scenario) if isinstance(entries, dict) else None
        level_keys = tuple(f'L{i}' for i in range(5))
        if (not isinstance(spec, dict) or set(spec) != {'manual', 'seed', 'overrides'}
                or spec['manual'] not in level_keys
                or type(spec['seed']) is not int
                or not isinstance(spec['overrides'], dict)
                or any(not isinstance(role, str) or role not in trial['team'] or not isinstance(item, dict)
                       for role, item in spec['overrides'].items())):
            raise ValueError('scenarios.json: scenario expects manual, nonbool integer seed and overrides by known role')
        scenario_seed = spec['seed']
        guide = play_contract.read(folder / 'manual.json')
        levels = guide.get('levels') if isinstance(guide, dict) else None
        if (not isinstance(guide, dict) or not play_contract.text(guide.get('objective'))
                or not isinstance(levels, dict) or spec['manual'] not in levels
                or any(key not in level_keys or (value != '' if key == 'L0' else not play_contract.text(value))
                       for key, value in levels.items())):
            raise ValueError('manual.json: expected a text objective and text L0-L4 levels')
        seats_spec = {}
        for role in trial['team']:
            persona = trial['team'][role]
            base = profiles.get(persona) if isinstance(profiles, dict) else None
            if not isinstance(base, dict) or set(base) != {'reading', 'attentionLoss', 'motorLoss'}:
                raise ValueError(f'scenarios.json: profile for {persona} expects exactly reading, attentionLoss and motorLoss')
            merged = dict(base)
            overrides = spec['overrides'].get(role, {})
            if set(overrides) - set(base):
                raise ValueError('scenarios.json: override keys must be reading, attentionLoss or motorLoss')
            merged.update(overrides)
            if (merged['reading'] not in ('read', 'skip')
                    or any(type(merged[key]) not in (int, float) or type(merged[key]) is bool
                           or not math.isfinite(merged[key]) or not 0 <= merged[key] <= 1
                           for key in ('attentionLoss', 'motorLoss'))):
                raise ValueError('scenarios.json: reading must be read or skip, losses finite probabilities in [0, 1]')
            seats_spec[role] = merged
        rules_by_role = {role: guide['objective'] + '\n' + (levels[spec['manual']] if seats_spec[role]['reading'] == 'read' else '')
                         for role in trial['team']}

    def seat_rules(role):
        return rules_by_role[role] if rules_by_role is not None else rules
    motives = json.loads((folder / "motives.json").read_text(encoding="utf-8"))
    trial = dict(trial, players={r: dict(p, motive=motives[trial["team"][r]]) if r in trial["team"] else p
                                for r, p in trial["players"].items()})
    local = LocalModel(args.port, args.model)
    runtime = local.describe() if args.brain == "local" else {"weights": "Worker"}
    losses = {}
    if 'KL_ATTENTION_LOSS' in os.environ or 'KL_MOTOR_LOSS' in os.environ:
        if args.decision != 'choice' or args.observation != 'data' or args.encoding != 'raw':
            raise ValueError('loss simulation requires raw data choice')
        losses = dict(attention_loss=play_choice.loss_probability('attention', float(os.getenv('KL_ATTENTION_LOSS', '0'))),
                      motor_loss=play_choice.loss_probability('motor', float(os.getenv('KL_MOTOR_LOSS', '0'))),
                      seed=int(os.getenv('KL_LOSS_SEED', '0')))
        runtime['losses'] = losses
    choice_port = args.choice_port or args.port
    scorer = None
    if only_screens and (args.prewarm_decider or args.prewarm_choice):
        raise ValueError("screen-only Workers do not use a local classifier to prewarm")
    if only_screens:
        runtime["classifier"] = dict(weights="Worker", observation="screen")
    elif args.decider:
        meta = play_contract.read(args.decider / "model.verify.json")
        if not meta.get("verified"):
            raise ValueError("expected verified local bundle")
        runtime["classifier"] = dict(weights=meta["repo"], revision=meta["revision"], bundle=args.decider.name)
    elif args.openjev:
        manifest_hash = hashlib.sha256((args.openjev / "model" / "manifest.json").read_bytes()).hexdigest()
        runtime["classifier"] = dict(weights="OpenJev", execution="expanded", manifestSha256=manifest_hash)
    elif args.nanojev:
        runtime["classifier"] = dict(weights="NanoJev/unified-games-v1", sha256=play_nanojev.WEIGHTS)
    elif args.decision == "choice":
        runtime["classifier"] = LocalModel(choice_port, "choice").describe()
    if args.prewarm_decider:
        runtime["prewarmDecider"] = True
    if args.prewarm_choice:
        runtime["prewarmChoice"] = True
    visual = load_visual(folder) if args.observation != "data" else None
    protocol = hashlib.sha256()
    persona_choice = getattr(args, "persona_choice", False)
    config = play_contract.read(folder / "config.json")
    strategic = []
    if args.split_decisions or args.intent_memory or persona_choice:
        strategic = play_contract.strategic_events(folder, config["roles"])
    if persona_choice:
        runtime["personaChoice"] = True
    if args.intent_memory:
        runtime["intentMemory"] = True
    if strategic:
        runtime["strategicEvents"] = strategic
        protocol.update((folder / "routing.json").read_bytes())
    vocabulary = None
    if args.encoding == "semantic":
        vocabulary = play_contract.load(folder, trial["team"])
        protocol.update((folder / "decision.json").read_bytes())
        protocol.update(Path(play_contract.__file__).read_bytes())
        runtime["encoding"] = args.encoding
    if args.openjev or args.nanojev or args.decider:
        protocol.update(Path(play_nanojev.__file__).read_bytes())
    if args.openjev:
        protocol.update(Path(play_openjev.__file__).read_bytes())
    if args.decider:
        protocol.update(Path(play_decider.__file__).read_bytes())
    if visual:
        protocol.update((folder / "visual.py").read_bytes())
    if experience:
        protocol.update(Path(play_experience.__file__).read_bytes())
    for source in (Path(__file__), Path(play_choice.__file__), Path(play_worker.__file__),
                   folder / "agent.luau", folder / "agent.txt"):
        protocol.update(source.read_bytes())
    for name in ("seat_protocol.py", "seat_rules.py", "playRound.luau", "policy.luau"):
        if (folder / name).is_file():
            protocol.update((folder / name).read_bytes())
    if rules_by_role and not scenario:
        protocol.update(json.dumps(rules_by_role, sort_keys=True).encode())
        for source in getattr(exchange, "sources", ()):
            protocol.update(source.read_bytes())
    identity = dict(trial=trial, model=args.model if args.brain == "local" else "worker", runtime=runtime, driver=getattr(exchange, "driver", "agent-lune"),
                    brain=args.brain, decision=args.decision, clock=args.clock, observation=args.observation,
                    protocol=protocol.hexdigest())
    if screens:
        identity["perceptions"] = {role: config_session.seats[role].perception.mode for role in trial["team"]}
    if manual:
        identity['exposure'] = dict(available=manual, reading=reading, source='manual', presented=rules)
    if seats_spec is not None:
        identity['scenario'] = dict(name=scenario, manual=spec['manual'], seed=spec['seed'],
                                    seats=seats_spec, prior=rules_by_role,
                                    practiceModel='synthetic practice, not measured skill')
    if experience:
        identity["experience"] = dict(enabled=True, modes=modes, round=experience_round, maxRounds=play_experience.MAX_ROUNDS,
                                      episodeLimit=play_experience.EPISODE_LIMIT, carried=experience_seed is not None)
    game = {name: hashlib.sha256((folder / name).read_bytes()).hexdigest()
            for name in getattr(exchange, "game_sources", config["sources"]) if name.startswith("../")}
    before = None
    if args.baseline:
        path = out.parent / args.baseline / "agent" / trial["id"] / "assessment.json"
        before = json.loads(path.read_text(encoding="utf-8"))
        check_baseline(before, identity)
    histories = {role: [] for role in trial["team"]}
    models = {}
    choice = None
    intro = None
    prefix = {}
    manifest = dict(identity=identity, game=game, baseline=args.baseline)
    if args.resume_from:
        source = out.parent / args.resume_from / "agent" / trial["id"]
        previous = json.loads((source / "identity.json").read_text(encoding="utf-8"))
        old = previous["identity"]
        if ((source / "result.json").exists() or previous["game"] != game
                or any(old.get(key, "data" if key == "observation" else None) != identity[key]
                       for key in identity if key != "protocol")):
            raise ValueError("resume requires an interrupted Worker Direct run with the same game and trial")
        for role in histories:
            log = source / f"{role}.jsonl"
            prefix[role] = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()] if log.exists() else []
        manifest["restored"] = dict(run=args.resume_from, protocol=old["protocol"],
                                    counts={role: len(rows) for role, rows in prefix.items()})

    def frame(request, index):
        path = root / "frames" / request["role"] / f"{index:04}.png"
        path.parent.mkdir(exist_ok=True, parents=True)
        visual.render(path, trial["variant"], request)
        return path

    submitted_snapshots = {}

    def plan(role, request, recent):
        if role in screens and request is not None:
            request = model_input(request)
        if visual:
            if request is None:
                request = dict(intro, role=role)
                image = frame(request, 0)
            else:
                image = root / request["frame"]
            request = visual_input(request, image, True)
        data = dict(player=seat(trial, role), current=request,
                    recent=[dict(action=t["action"]) if config_session.seats[role].perception.mode == "screen"
                            else dict(view=t["view"], action=t["action"]) for t in recent])
        prompt = ("Set a high-level objective and tradeoff priorities for your seat based on your persona, "
                  "recent outcomes and partner cues. Two short English noun phrases only. "
                  "Do not give tactical instructions or name any button or action. "
                  "A separate model handles execution. Return JSON objective and priorities.\n" + seat_rules(role))
        if role in experiences:
            prompt += "\nUse the last reflection to adapt priorities when the same situation recurs."
            data['experience'] = (submitted_snapshots[role] if role in submitted_snapshots
                                  else experiences[role].snapshot())
        result = models[role].ask(prompt, data, obj(objective=TEXT, priorities=TEXT), 256)
        if args.intent_memory:
            result['intent'] = plan_intent(models[role], rules, role, data['player']['motive'], request['view'] if request else None,
                                           data['recent'], experience=data.get('experience'))
        return result

    def apply_experience_revision(role, applied):
        memory = experiences[role]
        memory.state = play_experience.checked_state(copy.deepcopy(applied["state"]))
        memory.seen_lives = applied["seenLives"]
        memory.revision = applied["revisionCount"]
        memory.initialized = applied["initialized"]
        if applied["entry"]:
            with (root / f"{role}.experience.jsonl").open("a", encoding="utf-8") as stream:
                print(json.dumps(applied["entry"], ensure_ascii=False), file=stream)

    def act(request):
        nonlocal intro
        if request.get("event") == "clock-sync" and choice and choice.realtime:
            choice.origin = time.monotonic() - request["elapsed"]
            return
        if request.get("event") == "start" and "role" not in request:
            intro = request
            choice.start(histories)
            return "Ready"
        role = request["role"]
        history = histories[role]
        if role in screens and request.get("perception") != config_session.seats[role].perception.mode:
            raise ValueError(f"{role}: missing or mismatched Studio perception")
        if manual or seats_spec is not None:
            request = {k: v for k, v in request.items() if k not in ('question', 'criteria')}
        attention_miss = None
        if seats_spec is not None:
            attention_miss = False
            if 'ping' in request['view']:
                draw = play_choice.loss_draw(scenario_seed, role, request['event'], request['view']['elapsed'], 'attention')
                if draw < seats_spec[role]['attentionLoss']:
                    attention_miss = True
                    request = dict(request, view={k: v for k, v in request['view'].items() if k != 'ping'})
        image = None
        if visual:
            image = frame(request, len(history) + 1)
            request = dict(request, frame=image.relative_to(root).as_posix())
        if len(history) < len(prefix.get(role, [])):
            turn = prefix[role][len(history)]
            if (any(turn.get(key) != value for key, value in request.items() if key != "criteria")
                    or turn["action"] not in request["actions"]):
                raise ValueError("cannot restore: seat observation or legal actions changed")
        else:
            if any(len(histories[r]) < len(rows) for r, rows in prefix.items()):
                raise ValueError("cannot restore: seat order changed")
            memory = None
            if role in experiences and not choice:
                seat_memory = experiences[role]
                revision = seat_memory.prepare(request)
                if revision:
                    with (root / f"{role}.experience.jsonl").open("a", encoding="utf-8") as stream:
                        print(json.dumps(revision, ensure_ascii=False), file=stream)
                memory = seat_memory.snapshot()
            turn = (choice.act(request, history) if choice else
                    decide(models[role], seat_rules(role), trial, {k: v for k, v in request.items() if k != "criteria"},
                           history, image, experience=memory, manual_mode=bool(manual) or seats_spec is not None))
            if persona_choice and request["event"] in strategic:
                turn["confidence"] = None
            if vocabulary:
                turn["decisionInput"], turn["candidateMap"] = play_contract.encode(vocabulary, turn)
        if seats_spec is not None:
            prior = None
            effective = None
            motor_miss = False
            if turn['action'] != 'Wait':
                prior = practice_state[role].get(turn['action'], 0)
                effective = seats_spec[role]['motorLoss'] / (1 + prior)
                if 'Wait' in request['actions'] and play_choice.loss_draw(
                        scenario_seed, role, request['event'], request['view']['elapsed'], 'motor') < effective:
                    turn = dict(turn, intendedAction=turn['action'], action='Wait')
                    motor_miss = True
            if turn['action'] != 'Wait':
                practice_state[role][turn['action']] = practice_state[role].get(turn['action'], 0) + 1
            turn = dict(turn, attentionMiss=attention_miss, motorMiss=motor_miss,
                        simulatedReactionSeconds=request['budget'], infrastructureDeadlineMiss=None,
                        priorExecutions=prior, effectiveMotorLoss=effective)
        history.append(turn)
        if role in experiences:
            experiences[role].record(turn)
        with (root / f"{role}.jsonl").open("a", encoding="utf-8") as stream:
            print(json.dumps(turn, ensure_ascii=False), file=stream)
        return turn["action"]

    if root.exists():
        if experience:
            raise ValueError("experience rounds require a fresh root")
        if ((root / "assessment.json").exists() or not (root / "result.json").exists()
                or json.loads((root / "identity.json").read_text(encoding="utf-8")) != manifest):
            raise ValueError("completed, interrupted or different play; use a new run name")
        result = json.loads((root / "result.json").read_text(encoding="utf-8"))
        for role in histories:
            lines = (root / f"{role}.jsonl").read_text(encoding="utf-8").splitlines()
            histories[role] = [json.loads(line) for line in lines]
    else:
        root.mkdir(parents=True)
        write(root / "identity.json", manifest)
    for role in histories:
        if args.brain == "worker":
            box = stack.enter_context(play_worker.Mailbox(getattr(exchange, "worker_root", root / "workers") / role))
            (box.path / "spec.md").write_text(worker_brief(box.path, role, "screen" if role in screens else args.observation), encoding="utf-8")
            models[role] = WorkerModel(box)
        else:
            models[role] = local
    if practice is not None and (not isinstance(practice, dict) or set(practice) - set(histories)
                                 or any(not isinstance(counts, dict)
                                        or any(not isinstance(a, str) or type(c) is not int or c < 0
                                               for a, c in counts.items())
                                        for counts in practice.values())):
        raise ValueError('carried practice expects per-seat action count maps')
    practice_state = {role: dict((practice or {}).get(role, {})) for role in histories}
    experiences = {}
    if experience:
        seeds = experience_seed or {}
        if set(seeds) - set(histories):
            raise ValueError("carried experience has an unknown seat")
        memory_roles = [role for role in histories if play_experience.uses_memory(modes[role])]
        if set(seeds) - set(memory_roles):
            raise ValueError("carried experience requires a memory-enabled seat")
        experiences = {role: play_experience.SeatExperience(models[role], seat_rules(role), seat(trial, role), seeds.get(role))
                       for role in memory_roles}
        if experience_seed is not None:
            write(root / "experience.seed.json", seeds)
    if not (root / "result.json").exists():
        with ExitStack() as playing:
            if args.decision == "choice":
                if not only_screens and (args.openjev or args.nanojev or args.decider):
                    started = time.monotonic()
                    if args.decider:
                        env = args.decider.parent / "d3" if args.decider.name.startswith("d3-") else args.decider
                        model = play_nanojev.ChoiceProcess(env, play_decider.__file__, args.decider / "model")
                    else:
                        model = play_openjev.OpenJev(args.openjev) if args.openjev else play_nanojev.NanoJev(args.nanojev)
                    playing.callback(model.close)
                    scorer = model.score
                    write(root / "startup.json", dict(loadAndWarmupSeconds=time.monotonic() - started))
                if vocabulary:
                    scorer = play_contract.semantic_scorer(vocabulary, scorer or partial(play_choice.classify, choice_port))
                warmup = partial(play_choice.warm_choice, choice_port) if args.prewarm_choice else None
                if args.prewarm_decider:
                    warmup = partial(model.score, "", {}, dict(role="test", event="warmup", view={}, actions=["A", "B"], question="Select one."))
                prepare = accept = None
                if experiences:
                    prepare = experience_prepare(experiences, submitted_snapshots)
                    accept = apply_experience_revision
                base_scorer = scorer or partial(play_choice.classify, choice_port)

                def seat_aware(score):
                    def wrapped(_rules, strategy, request):
                        role = request["role"]
                        if role in screens:
                            return screen_scores(models[role], seat_rules(role), strategy, request)
                        return score(seat_rules(role), strategy, request)
                    return wrapped

                def strategic_score(rules, strategy, request):
                    if persona_choice:
                        role = request["role"]
                        memory = experiences[role].snapshot() if role in experiences else None
                        return persona_scores(models[role], rules, seat(trial, role)["motive"], request, memory)
                    return play_choice.classify(args.port, rules, strategy, request)

                choice = play_choice.ChoiceRuntime(choice_port, rules, args.clock == "realtime", plan, seat_aware(base_scorer), warmup=warmup,
                                                   strategic=() if args.intent_memory else strategic,
                                                   intent_events=strategic if args.intent_memory else (),
                                                   upper=seat_aware(strategic_score), prepare=prepare, accept=accept, **losses)
                if args.prewarm_decider:
                    choice.warmup_lead = 0.25
                playing.callback(choice.close)
                if not visual:
                    choice.start(histories)
            driver_trial = dict(trial, intro="intro") if visual and choice else trial
            write(root / "session.json", asdict(config_session))
            result = session.play(folder, root, driver_trial, act)
            if any(len(histories[r]) < len(rows) for r, rows in prefix.items()):
                raise ValueError("cannot restore: round ended early")
            write(root / "result.json", result)
            if choice and experiences:
                choice.drain()
            if choice and choice.realtime:
                time.sleep(max(0, choice.origin + result["elapsed"] - time.monotonic()))
    if result["mode"] != trial["variant"] or not all(histories.values()):
        raise ValueError("incomplete agent run")
    for role, turns in histories.items():
        actual = [(e["role"], round(e["at"], 3), e["value"]) for e in result["events"]
                  if e["role"] == role and e["kind"] == "decisionInput"]
        if actual != [(t["role"], t["view"]["elapsed"], t["action"]) for t in turns]:
            raise ValueError("seat choices do not match the driver")
    note = getattr(exchange, "note", auto_note if config.get("notes") == "tandem" else basic_note)
    replay_notes(root, [(trial, result)], note)
    if args.defer_assessment or ("assessment" not in config_session.observers and not experience):
        print(f"{root}: gameplay complete; assessment deferred")
        return
    outcome = {k: v for k, v in result.items() if k != "events"}
    outcome["shared"] = [e for e in result["events"] if e["role"] == "team"]
    continuation = None
    if experiences:
        decisions = {role: memory.finish(outcome) for role, memory in experiences.items()}
        kind = play_experience.continuation(modes, decisions)
        retry = kind is not None
        capped = experience_round >= play_experience.MAX_ROUNDS
        experience_record = dict(round=experience_round, outcome=outcome, decisions=decisions,
                                 retry=retry, capped=capped, modes=modes, continuation=kind,
                                 memories={role: memory.snapshot() for role, memory in experiences.items()})
        carried = {role: memory.carried(outcome, decisions[role]) for role, memory in experiences.items()}
        for role, path in profile_paths.items():
            snapshot = dict(role=role, persona=trial["team"][role], memory=carried[role])
            write(root / f"{role}.profile.json", snapshot)
            if modes[role] == "persistent":
                path.parent.mkdir(parents=True, exist_ok=True)
                write(path, snapshot)
        if retry and not capped:
            child_out = out / "experience" / f"round-{experience_round + 1}"
            continuation = (experience_round + 1, child_out, carried)
            experience_record["carried"] = carried
            experience_record["nextRound"] = child_out.relative_to(out).as_posix()
        write(root / "experience.json", experience_record)
    seats = {}
    metrics = "、".join(f"{label}{result[key]}" for key, label in (("hits", "被弾"), ("heals", "回復"))
                       if key in result)
    lines = ["# 自律プレイの所見（AI評価・人間の測定ではありません）", "",
             f"{trial['variant']} / {runtime['weights']} / {args.decision} / {args.clock} / {args.observation} / {trial['id']}",
             f"[実入力と結果](result.json)　{'完走' if result['clear'] else '失敗'}、"
             f"{result['score']}点" + (f"、{metrics}" if metrics else ""), ""]
    for role, turns in histories.items():
        report = assess(models[role], seat_rules(role), seat(trial, role), turns, outcome)
        seats[role] = report
        write(root / f"{role}.assessment.json", report)
        lines.append(f"## [{role}]({role}.jsonl) / {trial['team'][role]}\n")
        for axis, item in [("overall", report["overall"]), *report["dimensions"].items()]:
            turn = turns[item["turn"] - 1]
            at = turn["view"]["elapsed"]
            link = f" [画像]({turn['frame']})" if "frame" in turn else ""
            lines.append(f"- {DIMENSIONS.get(axis, '総合')} {item['score']}/5 "
                         f"({at:.2f}秒 `{turn['action']}`){link} {item['comment']}")
        target = report["target"]
        lines.append(f"\n次の検証: {DIMENSIONS[target['axis']]} ({target['direction']}) {target['suggestion']}\n")
    record = dict(**manifest, seats=seats, turns={r: len(h) for r, h in histories.items()})
    if before:
        record["gameChanged"] = before["game"] != game
        record["comparison"] = {r: compare(before["seats"][r], seats[r]) for r in seats}
        if not record["gameChanged"]:
            lines.append("同一ゲームの再試行。改善の採否は判定しません。")
            for row in record["comparison"].values():
                row["accepted"] = None
    (root / "assessment.md").write_text("\n".join(lines), encoding="utf-8")
    write(root / "assessment.json", record)
    print(root, result["clear"], result["score"])
    if continuation:
        next_round, child_out, carried = continuation
        with ExitStack() as child_stack:
            run_session(args, folder, trial, child_out, exchange, child_stack,
                        experience_round=next_round, experience_seed=carried, practice=practice_state,
                        profile_root=profile_root)
