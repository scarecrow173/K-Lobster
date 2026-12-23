# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2", "pillow>=11"]
# ///
"""Plan ordered teams, replay game policies, or attach one policy to a Studio client."""
import argparse
import asyncio
import copy
import hashlib
import itertools
import json
import math
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

import play_bench
import play_contract
from play_agent import experience_request, run_agent
from play_feedback import auto_note, export_notes, replay_notes
from play_pipe import exchange
from play_session import PlaySession, SessionConfig, read_inputs
from play_studio import connect
from play_studio_agent import StudioExchange, load_adapter


PRESETS = {
    "autoplay": ("fixed", "rule", "fixed", "data"),
    "local-direct": ("local", "direct", "paused", "data"),
    "worker-direct": ("worker", "direct", "paused", "data"),
    "local-hierarchical": ("local", "choice", "realtime", "data"),
    "worker-hierarchical": ("worker", "choice", "realtime", "data"),
    "worker-visual": ("worker", "direct", "paused", "image"),
    "worker-visual-hierarchical": ("worker", "choice", "realtime", "mixed"),
}


def resolve_preset(args):
    if args.preset:
        if args.mode not in ("agent", "studio-agent") or any((args.brain, args.decision, args.clock)):
            raise ValueError("use --preset with agent instead of explicit brain, decision or clock")
        args.brain, args.decision, args.clock, args.observation = PRESETS[args.preset]
    else:
        args.brain = args.brain or "local"
        args.decision = args.decision or "direct"
        args.clock = args.clock or "paused"
        args.observation = "data"


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    temp.replace(path)


def plan(folder, config, variant=None):
    roles = config["roles"]
    names = config["personas"]
    if not roles or len(set(roles)) != len(roles) or not names or len(set(names)) != len(names):
        raise ValueError("expected distinct roles and persona IDs")
    if any(not re.fullmatch("[A-Za-z0-9_-]+", token) for token in roles + names):
        raise ValueError("use simple persona and role IDs")
    profiles = {name: read(folder / f"{name}.json") for name in names}
    for team in itertools.product(names, repeat=len(roles)):
        for index, offset in enumerate(config["offsets"]):
            trial = dict(id="-".join((*team, str(index))), offset=offset,
                         team=dict(zip(roles, team)), players=dict(zip(roles, (profiles[n] for n in team))))
            if variant:
                trial["variant"] = variant
            yield trial


def summary(records):
    groups = defaultdict(list)
    for trial, result in records:
        team = trial["team"]
        groups["all"].append(result)
        groups["team/" + "/".join(team.values())].append(result)
        for role, name in team.items():
            groups[f"{role}/{name}"].append(result)
        for name in set(team.values()):
            groups[f"persona/{name}"].append(result)
    report = {}
    for key, rows in sorted(groups.items()):
        clears = sum(r["clear"] for r in rows)
        hits = sum(r["hits"] for r in rows)
        stats = dict(rounds=len(rows), clears=clears, goalRate=clears / len(rows),
                     meanScore=sum(r["score"] for r in rows) / len(rows), hits=hits)
        if all("heals" in r for r in rows):
            stats["heals"] = sum(r["heals"] for r in rows)
        if all(r.get("bonusScore") is not None for r in rows):
            stats["meanBonusScore"] = sum(r["bonusScore"] for r in rows) / len(rows)
            stats["meanBaseScore"] = sum(r["score"] - r["bonusScore"] for r in rows) / len(rows)
        if all("hazards" in r for r in rows):
            hazards = sum(r["hazards"] for r in rows)
            stats.update(hazards=hazards, hitRate=hits / hazards)
        report[key] = stats
    return report


def validate_comparison(trials, previous):
    def conditions(items):
        return [{k: v for k, v in trial.items() if k != "variant"} for trial in items]

    if conditions(previous) != conditions(trials):
        raise ValueError("different trial plans")
    current = {t.get("variant") for t in trials}
    baseline = {t.get("variant") for t in previous}
    if current == baseline == {None}:
        return
    if len(current) != 1 or len(baseline) != 1 or None in current | baseline or current == baseline:
        raise ValueError("compare two distinct explicit variants; run plan --variant for each Studio run")


def difference(report, before):
    return {key: {name: v - before[key][name] for name, v in group.items() if name in before[key]}
            for key, group in report.items()}


def replay(folder, config, trials, out, baseline):
    sources = [folder / name for name in config["sources"]]
    hashes = {p.as_posix(): hashlib.sha256(p.read_bytes()).hexdigest() for p in sources}
    manifest = dict(trials=trials, sources=hashes)
    manifest_file = out / "manifest.json"
    if manifest_file.exists() and read(manifest_file) != manifest:
        raise ValueError("inputs changed; choose a new run name")
    previous = read(baseline / "manifest.json")["trials"] if baseline else []
    if baseline:
        validate_comparison(trials, previous)
    save(manifest_file, manifest)

    def result(directory, trial):
        row = read(directory / (trial["id"] + ".json"))
        if (row["id"] != trial["id"] or ("variant" in trial and row.get("mode") != trial["variant"])
                or type(row["clear"]) is not bool or not row["events"]
                or row["hazards"] <= 0 or not 0 <= row["hits"] <= row["hazards"]
                or row["score"] < 0):
            raise ValueError(f"invalid result for {trial['id']}")
        return row

    pending = []
    for trial in trials:
        try:
            result(out, trial)
        except (FileNotFoundError, KeyError, ValueError, TypeError):
            pending.append(trial)
    if pending:
        save(out / "pending.json", pending)
        subprocess.run(["lune", "run", folder / config["driver"], out / "pending.json", out], check=True)
        save(out / "pending.json", [])
    rows = [(t, result(out, t)) for t in trials]
    replay_notes(out, rows)
    report = summary(rows)
    save(out / "summary.json", report)
    print("replay", report["all"])
    if baseline:
        before = summary([(t, result(baseline, t)) for t in previous])
        delta = difference(report, before)
        save(out / "comparison.json", dict(baseline=baseline.name, delta=delta))
        print("delta", delta["all"])


def studio_results(trials, out):
    completed, pending, feedback = [], [], {}
    automatic = {}
    feedback_errors = {}
    for trial in trials:
        run = out / trial["id"]
        roles = trial["team"]
        try:
            seats = {role: read(run / f"{role}.json") for role in roles}
            if any(len({s[k] for s in seats.values()}) != len(roles) for k in ("client", "player")):
                raise ValueError("duplicate client or player")
            common = []
            for role, seat in seats.items():
                view = seat["result"]
                if (seat["trial"] != trial or seat.get("error") or view["solo"] or view["role"] != role
                        or ("variant" in trial and view.get("mode") != trial["variant"])
                        or view["status"] not in ("Failed", "Clear") or not seat["events"]):
                    raise ValueError(f"invalid {role} play")
                hits = sum(e["value"] for e in seat["events"] if e["kind"] == "damage")
                heals = sum(e["value"] for e in seat["events"] if e["kind"] == "heal")
                common.append((view["status"], view["elapsed"], view["score"], view["lives"], hits, heals,
                               view.get("coins"), view.get("combo"), view.get("bonusScore")))
            if len(set(common)) != 1:
                raise ValueError("clients disagree")
            status, elapsed, score, lives, hits, heals, coins, combo, bonus = common[0]
            completed.append(dict(id=trial["id"], status=status, clear=status == "Clear",
                                  elapsed=elapsed, score=score, lives=lives, hits=hits, heals=heals,
                                  coins=coins, finalCombo=combo, bonusScore=bonus))
        except (OSError, KeyError, ValueError, TypeError) as exc:
            pending.append(dict(id=trial["id"], reason=str(exc) if run.exists() else "not started"))
            continue
        for role, seat in seats.items():
            path = run / f"{role}.feedback.json"
            key = f"{trial['id']}/{role}"
            automatic[key] = auto_note(trial, role, seat["events"], status == "Clear", score)
            if not path.exists():
                continue
            try:
                note = read(path)
                times = [e["at"] for e in seat["events"]]
                evidence = note["evidenceSeconds"]
                if (note["role"] != role or note["persona"] != roles[role]
                        or not all(isinstance(note[k], str) and note[k].strip() for k in ("observation", "suggestion"))
                        or not isinstance(evidence, list) or not evidence
                        or any(type(t) not in (int, float) or not any(abs(t - at) < 0.05 for at in times)
                               for t in evidence)):
                    raise ValueError("feedback does not match the seat or its events")
                feedback[key] = note
            except (OSError, KeyError, ValueError, TypeError, OverflowError) as exc:
                feedback_errors[key] = str(exc)
    by_id = {t["id"]: t for t in trials}
    totals = summary([(by_id[row["id"]], row) for row in completed])
    return dict(completed=completed, pending=pending, feedback=feedback, feedbackErrors=feedback_errors,
                automaticFeedback=automatic, summary=totals)


def live_report(trials, out, baseline=None):
    report = studio_results(trials, out)
    completed = report["completed"]
    report["coverage"] = dict(completed=len(completed), planned=len(trials), partial=bool(report["pending"]))
    if baseline:
        previous = read(baseline / "plan.json") if (baseline / "plan.json").exists() else trials
        validate_comparison(trials, previous)
        prior = studio_results(previous, baseline)
        if not completed or {r["id"] for r in prior["completed"]} != {r["id"] for r in completed}:
            raise ValueError("only compare identical non-empty sets of completed Studio trials")
        report["baseline"] = baseline.name
        if report["pending"]:
            print(f"Partial comparison: {len(completed)}/{len(trials)} matched trials; not a full-plan estimate")
        report["delta"] = difference(report["summary"], prior["summary"])
    export_notes(out, report["automaticFeedback"], report["feedback"])
    save(out / "studio.json", report)
    for key, problem in report["feedbackErrors"].items():
        print(f"Excluded feedback {key}: {problem}")
    print(f"Studio: {len(completed)} complete, {len(report['pending'])} pending")
    print(f"Feedback: {len(report['automaticFeedback'])} automatic reports, {len(report['feedback'])} Worker originals")
    return report


def worker_specs(args, folder, trial, out):
    roles = list(trial["team"])
    variant = f" --variant {trial['variant']}" if "variant" in trial else ""
    if len(args.clients) != len(roles) or len(set(args.clients)) != len(roles):
        raise ValueError("supply a distinct client ID for each role in plan order")
    run = out / trial["id"]
    run.mkdir(exist_ok=True)
    for role, client in zip(roles, args.clients):
        if not re.fullmatch("[a-zA-Z0-9-]+", client):
            raise ValueError("invalid client ID")
        name = trial["team"][role]
        spec = run / f"{role}.md"
        if spec.exists() or (run / f"{role}.ready").exists():
            raise ValueError("choose a new run name for new dispatches")
        spec.write_text(
            f"Read {args.worker_guide.resolve().as_posix()} before anything else.\n"
            f"Goal: play {args.game} as {role} using {folder.as_posix()}/{name}.json. "
            "Read that persona and .apm/skills/studio-connect/SKILL.md. The local multiplayer "
            "session is already running. Do not change Studio, code or git. Run only your seat "
            "with a 330 second timeout. Your client executes the persona policy in real time.\n"
            f"mise run playtest -- seat {args.game} {args.run} --trial {args.trial} --role {role} --client {client}{variant}\n"
            f"Read only your own {run.as_posix()}/{role}.json and {role}.png. "
            f"Write {run.as_posix()}/{role}.feedback.json as UTF-8 JSON with keys "
            f'role ("{role}"), persona ("{name}"), observation, evidenceSeconds (array of actual numeric event times), suggestion. '
            "Write in Japanese. Describe your role's experience from these events only, not human data. "
            "Never inspect partner reports. If the command fails, report the error instead of inventing feedback. "
            "Report the file path and result via worker_done.\n"
            "Placement: this machine (local), the user named it.\n", encoding="utf-8")
        print(spec)


def quote(value):
    return json.dumps(value, ensure_ascii=False)


async def live(args, folder, trial, out):
    role = args.role
    if role not in trial["players"]:
        raise ValueError("unknown role")
    def module(name):
        source = (folder / f"{name}.luau").read_text(encoding="utf-8")
        return f"(function()\n{source}\nend)()"

    run = out / trial["id"]
    run.mkdir(exist_ok=True)
    marker = run / f"{role}.ready"
    resuming = marker.exists()
    token = quote(f"{args.run}/{trial['id']}")
    prefix = (f'local r=game.ReplicatedStorage; local v=r[{quote(args.view)}]:Invoke(); '
              f'assert(v.role=={quote(role)} and not v.solo,"wrong seat"); ')
    persona = quote(quote(trial["players"][role]))
    code = (f'local p=game.HttpService:JSONDecode({persona}); local start={module("client")}; '
            f'return start(v.role,p,{trial["offset"]},{module("policy")},{token})')
    log_check = (f'local log=game.ReplicatedStorage.PlayLog; assert(log:GetAttribute("Trial")=={token},"different trial"); ')
    async with connect() as call:
        async def execute(body):
            return await call("execute_luau", studio_id=args.client, datamodel_type="Client", code=body)

        if args.mode == 'collect' or resuming:
            seat = read(marker)
            if seat["trial"] != trial or seat["client"] != args.client:
                raise ValueError("not the original client or trial")
            player = seat["player"]
        else:
            while await execute(prefix + 'return v.status') == 'Running':
                await asyncio.sleep(1)
            player = await execute(prefix + code)
            if not re.fullmatch(r"Player\d+", player):
                raise ValueError(f"failed to arm {role}: {player}")
            save(marker, dict(client=args.client, player=player, trial=trial))
        if args.mode == "seat" and role == next(iter(trial["team"])):
            markers = [run / f"{seat}.ready" for seat in trial["team"]]
            while not all(m.exists() for m in markers):
                await asyncio.sleep(0.5)
            seats = [read(m) for m in markers]
            if len({s["player"] for s in seats}) != len(seats) or any(s["trial"] != trial for s in seats):
                raise ValueError("inconsistent seats")
            started = await execute(log_check + 'if log.Value~="" or log:GetAttribute("Started") then return "running" end; '
                                    'if log:GetAttribute("Requested") then return "requested" end; ' + prefix +
                                    'if v.status=="Running" then return "running" end; log:SetAttribute("Requested",true); '
                                    'local b=r.__K_LOBSTER_AGENT; for _,x in {true,false} do '
                                    f'assert(b:Invoke("dispatch",{quote(args.restart)},x),"rejected") end; return "requested"')
            if started not in ("requested", "running"):
                raise RuntimeError(started)
            for _ in range(20):
                if await execute(log_check + 'return if log.Value~="" or log:GetAttribute("Started") then "running" else "waiting"') == 'running':
                    break
                await asyncio.sleep(0.5)
            else:
                raise RuntimeError("restart not observed; check the clients before starting a fresh test")
        while True:
            text = await execute(log_check + 'return if log.Value=="" then "waiting" else log.Value')
            if text != "waiting":
                break
            await asyncio.sleep(2)
        data = json.loads(text)
        if (data.get("error") or data["player"] != player or data["result"]["solo"]
                or ("variant" in trial and data["result"].get("mode") != trial["variant"])
                or data["result"]["role"] != role or not data["events"]):
            raise ValueError(str(data.get("error") or "invalid run"))
        path = run / f"{role}.json"
        save(path, dict(trial=trial, client=args.client, **data))
        save(run / f"{role}.auto.json", auto_note(trial, role, data["events"], data["result"]["status"] == "Clear", data["result"]["score"]))
        image = await call("screen_capture", studio_id=args.client, capture_id=f"KL-{out.name}-{role}")
        (run / f"{role}.png").write_bytes(image)
        if args.mode == "seat":
            for _ in range(20):
                if all((run / f"{seat}.png").exists() for seat in trial["team"]):
                    break
                await asyncio.sleep(0.5)
        print(path, data["result"])


def create_parser():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["plan", "replay", "specs", "seat", "collect", "report", "agent", "studio-agent", "session", "init", "doctor", "flow"])
    parser.add_argument("--session", type=Path, help="JSON match configuration for session mode")
    parser.add_argument("game")
    parser.add_argument("run", nargs="?")
    parser.add_argument("--baseline")
    parser.add_argument("--preset", choices=PRESETS)
    parser.add_argument("--scenario")
    parser.add_argument("--flow")
    parser.add_argument("--encoding", choices=("raw", "semantic"))
    parser.add_argument("--resume-from")
    parser.add_argument("--variant")
    parser.add_argument("--trial", type=int)
    parser.add_argument("--role")
    parser.add_argument("--client")
    parser.add_argument("--clients", nargs="+", default=[])
    parser.add_argument("--studio-server", help="Studio server ID for authoritative input recording")
    parser.add_argument("--poll-interval", type=float, default=0.03)
    parser.add_argument("--worker-guide", type=Path)
    parser.add_argument("--port", type=int, default=18087)
    parser.add_argument("--brain", choices=("local", "worker"))
    parser.add_argument("--decision", choices=("direct", "choice"))
    parser.add_argument("--choice-port", type=int)
    parser.add_argument("--defer-assessment", action="store_true", help="stop after local gameplay and event notes; rerun without flag to assess")
    parser.add_argument("--prewarm-choice", action="store_true")
    parser.add_argument("--prewarm-decider", action="store_true")
    parser.add_argument("--persona-choice", action="store_true")
    parser.add_argument("--split-decisions", action="store_true")
    parser.add_argument("--intent-memory", action="store_true")
    models = parser.add_mutually_exclusive_group()
    models.add_argument("--nanojev", type=Path, help="local NanoJev unified-games-v1 bundle with venv")
    models.add_argument("--openjev", type=Path, help="OpenJev bundle with model and venv")
    models.add_argument("--decider", type=Path, help="trusted local decision model bundle")
    parser.add_argument("--clock", choices=("paused", "realtime"))
    parser.add_argument("--model", default="local")
    return parser


def preset_session(args, roles):
    """Apply the existing brain/clock preset to a mode using a session driver."""
    studio = args.mode == "studio-agent"
    fixed = args.brain == "fixed"
    if args.observation != "data":
        raise ValueError("this session driver accepts data observations only")
    seats = {role: {"controller": "fixed-policy" if fixed else "agent"} for role in roles}
    spec = dict(runtime="studio" if studio else "lune", clock=args.clock, seats=seats,
                observers=["input-recording", "metrics"])
    if not fixed:
        spec["agent"] = dict(brain=args.brain, decision="hierarchical" if args.decision == "choice" else "direct",
                             experience=experience_request(args)[0])
        spec["observers"].append("assessment")
    return SessionConfig.parse(spec)


def configured_session(args, folder, config, trial, out, adapter):
    session = args.session_config
    controllers = session.controllers
    transport = None
    if trial["variant"] in config.get("sessionVariants", ()):
        if not hasattr(adapter, "session_transport"):
            raise ValueError("sessionVariants requires session_transport in the game adapter")
        transport = adapter.session_transport(args, trial)
        if not callable(transport) or not hasattr(transport, "validate"):
            raise ValueError("session_transport must return a callable driver with validate(trial)")
    if transport is None and (session.runtime == "studio" or set(controllers) != set(trial["team"])):
        if not adapter:
            raise ValueError("this game has no additional seat definitions")
        adapter.prepare_trial(args, folder, trial, read)
    if set(controllers) != set(trial["team"]):
        raise ValueError(f"expected seats {list(trial['team'])}")
    if transport is None and session.runtime == "lune" and adapter and hasattr(adapter, "validate_controllers"):
        adapter.validate_controllers(controllers, session.runtime)
    elif transport is None and session.runtime == "lune" and set(controllers.values()) != {"agent"}:
        raise ValueError("this adapter does not declare mixed seat support")
    for role, seat in session.seats.items():
        if seat.persona:
            if seat.persona not in config["personas"] and seat.persona != trial["team"][role]:
                raise ValueError(f"{role}: unknown persona {seat.persona}")
            trial["team"][role] = seat.persona
            trial["players"][role] = read(folder / f"{seat.persona}.json")
    trial["controllers"] = controllers
    if session.recording:
        rows = read_inputs(session.recording, trial, controllers)
        trial["recording"] = [row for row in rows if controllers[row["seat"]] == "recorded"]
        if transport is None and hasattr(adapter, "validate_recording"):
            adapter.validate_recording(trial["recording"], trial.get("opponent"))
    if transport is not None:
        transport.validate(trial)
    elif session.runtime == "studio":
        if any(s.controller == "cpu" and s.host != "studio-server" for s in session.seats.values()):
            raise ValueError("the multiplayer Studio driver runs CPU seats on the server")
        trial["luneSeats"] = [role for role, seat in session.seats.items() if seat.host == "lune"]
        if trial["luneSeats"] and not (folder / "seatHost.luau").is_file():
            raise ValueError("game adapter lacks a Lune seat host")
        transport = StudioExchange(args.clients, adapter, config, args.poll_interval,
                                   controllers=controllers, spectator="spectator" in session.observers,
                                   perceptions={r: s.perception.mode for r, s in session.seats.items() if s.controller == "agent"},
                                   multimodal={r for r, s in session.seats.items() if s.perception.multimodal},
                                   server_roles=[r for r, s in session.seats.items()
                                                 if s.controller == "agent" and s.host == "studio-server"],
                                   server=args.studio_server, capture_root=out)
        if "input-recording" in session.observers:
            if not args.studio_server or args.studio_server in args.clients:
                raise ValueError("Studio input recording requires a distinct --studio-server ID")
            transport.recording_server = args.studio_server
    elif args.clients:
        raise ValueError("Lune does not use Studio clients")
    else:
        transport = exchange
    trial["id"] = "-".join(trial["team"].values()) + "-" + str(args.trial)
    trial["players"] = {r: p for r, p in trial["players"].items() if controllers[r] != "cpu"}
    trial["team"] = {r: p for r, p in trial["team"].items() if controllers[r] == "agent"}
    if not trial["team"]:
        return PlaySession(session, transport).run_fixed(folder, out, trial)
    return run_agent(args, folder, trial, out, transport)


def main():
    if sys.argv[1:2] and sys.argv[1] in play_bench.MODES:
        return play_bench.main(sys.argv[1:])
    parser = create_parser()
    adapter = None
    if sys.argv[1:2] in (['studio-agent'], ['session']):
        preliminary, _ = parser.parse_known_args()
        if not re.fullmatch('[A-Za-z0-9_-]+', preliminary.game):
            parser.error('use a simple game name')
        try:
            game_folder = Path('games') / preliminary.game / 'playtest'
            if preliminary.mode == "studio-agent" or (game_folder / "studio_agent.py").is_file():
                adapter = load_adapter(game_folder)
        except ValueError as exc:
            parser.error(str(exc))
        if adapter:
            adapter.add_arguments(parser)
    args = parser.parse_args()
    if args.run == "":
        parser.error("empty run")
    for slug in [args.game, args.run or "none", args.flow or "none", args.baseline or "none", args.resume_from or "none"]:
        if not re.fullmatch("[A-Za-z0-9_-]+", slug):
            parser.error("use a simple name")
    folder = Path("games") / args.game / "playtest"
    if args.mode in ("init", "doctor"):
        if args.run:
            parser.error("no run name for init/doctor")
        if args.mode == "init":
            play_contract.init(folder)
        config = read(folder / "config.json")
        play_contract.doctor(folder, config, PRESETS, plan)
        print(f"{folder}: definition checks passed")
        return
    if not args.run:
        parser.error("run name required")
    if args.mode == "flow":
        if (not args.flow or any((args.preset, args.variant, args.brain, args.decision, args.clock, args.encoding))
                or args.trial is not None):
            parser.error("flow requires --flow NAME instead of explicit execution options")
        config = read(folder / "config.json")
        play_contract.doctor(folder, config, PRESETS, plan)
        flow = config["flows"].get(args.flow)
        if not flow:
            parser.error("unknown flow")
        args.mode = "agent"
        args.preset = flow["preset"]
        args.variant = flow["variant"]
        args.trial = flow["trial"]
        args.encoding = flow.get("encoding")
    elif args.flow:
        parser.error("--flow requires flow mode")
    if args.trial is None:
        args.trial = 0
    args.encoding = args.encoding or "raw"
    try:
        if args.mode == "session":
            if not args.session or any((args.preset, args.brain, args.clock, args.decision, args.scenario,
                                        args.baseline, args.resume_from)):
                parser.error("session requires --session FILE instead of preset, overrides or baseline")
            SessionConfig.parse(read(args.session)).configure(args)
        elif args.session:
            parser.error("--session requires session mode")
        else:
            resolve_preset(args)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
    if (args.mode in ("agent", "studio-agent") and args.decision == "choice" and args.choice_port is None
            and not (args.nanojev or args.openjev or args.decider or args.prewarm_choice)):
        args.decider = Path("build/deciders/d3-lite")
    if args.scenario is not None and (not args.scenario or args.mode != "agent" or (args.brain, args.decision, args.clock, args.observation) != ("local", "direct", "paused", "data")):
        parser.error("--scenario requires the agent local-direct preset")
    if args.persona_choice and (args.mode != "agent" or args.brain != "local" or args.clock != "paused"
                                or args.decision != "choice" or args.encoding != "raw" or args.split_decisions
                                or args.intent_memory or args.scenario or args.observation != "data"):
        parser.error("--persona-choice requires local paused hierarchical raw data without other routing")
    if args.split_decisions and not (args.mode in ("agent", "studio-agent") and args.brain == "local" and args.decision == "choice" and args.decider and args.encoding == "raw"):
        parser.error("--split-decisions requires a local hierarchical raw decider")
    if (args.intent_memory and (args.split_decisions or not (args.mode in ("agent", "studio-agent") and args.brain == "local" and args.decision == "choice"
            and args.clock == "realtime" and args.observation == "data" and args.decider and args.encoding == "raw"))):
        parser.error("--intent-memory requires a realtime local hierarchical raw data decider, without --split-decisions")
    if args.prewarm_decider and (not args.decider or not args.decider.name.startswith("d3-") or args.clock != "realtime"):
        parser.error("--prewarm-decider requires a realtime D3 bundle")
    if args.defer_assessment and (args.mode not in ("agent", "studio-agent") or args.brain != "local" or args.decision != "choice" or args.baseline):
        parser.error("--defer-assessment requires local hierarchical play without baseline")
    if args.prewarm_choice and (args.mode not in ("agent", "studio-agent") or args.decision != "choice" or args.clock != "realtime"
                                or args.nanojev or args.openjev or args.decider
                                or (args.brain == "local" and args.choice_port in (None, args.port))):
        parser.error("--prewarm-choice requires a separate realtime llama.cpp scorer")
    if args.encoding == "semantic" and (args.mode not in ("agent", "studio-agent") or args.decision != "choice"):
        parser.error("semantic encoding requires a hierarchical agent")
    if (args.nanojev or args.openjev or args.decider) and (args.mode not in ("agent", "studio-agent") or args.decision != "choice" or args.choice_port is not None):
        parser.error("--nanojev/--openjev/--decider requires a hierarchical agent, without --choice-port")
    config = read(folder / "config.json")
    if args.variant and args.variant not in config.get("variants", {}):
        parser.error(f"unknown variant; choose from {list(config.get('variants', {}))}")
    if args.variant in config.get("sessionVariants", ()):
        if args.mode not in ("agent", "studio-agent", "plan"):
            parser.error("use session with recorded controllers to replay this variant")
        if args.mode != "plan" and not args.session:
            if args.brain == "fixed" and args.baseline:
                parser.error("fixed session drivers do not support --baseline")
            try:
                adapter = adapter or load_adapter(folder)
                preset_session(args, config["roles"]).configure(args)
            except ValueError as exc:
                parser.error(str(exc))
    trials = list(plan(folder, config, args.variant))
    if not trials or len({t["id"] for t in trials}) != len(trials):
        parser.error("empty or ambiguous plan")
    out = Path("captures/playtest") / args.game / args.run
    out.mkdir(parents=True, exist_ok=True)
    if (out / "plan.json").exists() and read(out / "plan.json") != trials:
        parser.error("different plan or variant; choose a new run name")
    if args.mode in ("agent", "studio-agent"):
        if args.resume_from and (args.brain != "worker" or args.decision != "direct"):
            parser.error("resume-from requires Worker Direct")
        if args.clock == "realtime" and args.brain and args.decision != "choice":
            parser.error("realtime requires choice")
        if not args.variant or not 0 <= args.trial < len(trials) or not (folder / "agent.luau").is_file():
            parser.error("agent requires --variant, a valid --trial and an agent.luau driver")
        if hasattr(args, "session_config"):
            try:
                if not 0.01 <= args.poll_interval <= 0.2:
                    raise ValueError("invalid poll interval")
                return configured_session(args, folder, config, trials[args.trial], out, adapter)
            except (ValueError, OSError) as exc:
                parser.error(str(exc))
        if args.preset == "autoplay":
            if args.mode != "agent":
                parser.error("studio-agent requires a hierarchical local preset")
            return replay(folder, config, [trials[args.trial]], out, out.parent / args.baseline if args.baseline else None)
        if args.mode == "agent":
            return run_agent(args, folder, trials[args.trial], out, exchange)
        if ((args.brain, args.decision, args.clock, args.observation) != ("local", "choice", "realtime", "data")
                or args.encoding != "raw"):
            parser.error("studio-agent requires the local-hierarchical raw data preset")
        if args.baseline or args.resume_from:
            parser.error("studio-agent does not support baseline or resume yet")
        if not math.isfinite(args.poll_interval) or not 0.01 <= args.poll_interval <= 0.2:
            parser.error("--poll-interval must be between 0.01 and 0.2 seconds")
        try:
            studio_exchange = StudioExchange(args.clients, adapter, config, args.poll_interval)
            trial = copy.deepcopy(trials[args.trial])
            adapter.prepare_trial(args, folder, trial, read)
            if set(trial['team']) != set(studio_exchange.seat_rules) or set(trial['players']) != set(trial['team']):
                raise ValueError('Studio trial seats must match adapter rules')
        except ValueError as exc:
            parser.error(str(exc))
        return run_agent(args, folder, trial, out, studio_exchange)
    if args.mode == "plan":
        save(out / "plan.json", trials)
        print(out, len(trials))
    elif args.mode == "replay":
        replay(folder, config, trials, out, out.parent / args.baseline if args.baseline else None)
    elif args.mode == "report":
        live_report(trials, out, out.parent / args.baseline if args.baseline else None)
    elif args.mode == "specs":
        if not args.worker_guide or not args.worker_guide.is_file() or not 0 <= args.trial < len(trials):
            parser.error("provide --worker-guide and a valid trial index")
        worker_specs(args, folder, trials[args.trial], out)
    else:
        args.view = config["view"]
        args.restart = config["variants"][args.variant] if args.variant else config["restart"]
        if not args.client or not args.role or not 0 <= args.trial < len(trials):
            parser.error("live commands require --client, --role and a valid --trial index")
        asyncio.run(asyncio.wait_for(live(args, folder, trials[args.trial], out), 300))


if __name__ == "__main__":
    main()
