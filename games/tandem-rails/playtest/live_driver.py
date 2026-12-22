# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""Drive Tandem Rails in Studio. Hierarchical play uses D3-Lite on a running clock.

Start WatchLive in a Studio Server session, then run this from the repository root:

    uv run games/tandem-rails/playtest/live_driver.py --studio-id ID --preset local-hierarchical

The driver keeps one persistent local Studio MCP connection. It polls only the
public pending seat questions exposed by LiveMatch in the Server datamodel,
and submits validated action ids. Use local-direct to pause for each answer.
"""
import argparse
import asyncio
import json
import math
import os
import sys
import threading
import time
from contextlib import ExitStack
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

sys.path.insert(0, str(ROOT / "scripts"))
import play_agent
import play_choice
import play_decider
import play_nanojev
import play_worker
from play_studio import connect
from llm_match import LocalLLM, RULES, assert_public_view

TERMINAL_ROUND_STATUSES = {"Clear", "Failed"}
LIVE_STATUSES = {"connecting", "live", "failed"}
POLL_CODE = """
local folder=game.ServerScriptService.TandemRailsServer
local mode='%s'
local untilTime=os.clock()+0.5
repeat
    local driver=folder:FindFirstChild('LiveDriver')
    if not driver then
        return game.HttpService:JSONEncode({active=false,status='connecting',roundStatus='',elapsed=0,questions={}})
    end
    local packet=driver:Invoke(nil,mode)
    if mode=='paused' or #packet.questions>0 or packet.roundStatus~='Running'
        or packet.status=='failed' or os.clock()>=untilTime then
        return game.HttpService:JSONEncode(packet)
    end
    task.wait()
until false
"""
REPLY_CONTRACT = "Choose exactly one available action. Do not use hidden information."


def lua_quote(value):
    return json.dumps(str(value), ensure_ascii=False)


def submit_code(question_id, action):
    return (
        "local driver=game.ServerScriptService.TandemRailsServer.LiveDriver; "
        f"local accepted,reason=driver:Invoke({lua_quote(question_id)},{lua_quote(action)}); "
        "return game.HttpService:JSONEncode({accepted=accepted,reason=reason})"
    )


def decode_json(text, label):
    try:
        return json.loads(text)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{label} was not JSON: {text[:200]!r}") from exc


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def validate_question(item):
    if not isinstance(item, dict):
        raise RuntimeError("pending question is not an object")
    question_id = item.get("id")
    seat = item.get("seat")
    event = item.get("event")
    actions = item.get("actions")
    opportunity = item.get("opportunity")
    view = item.get("view")
    if not isinstance(question_id, str) or not question_id:
        raise RuntimeError("pending question lacks a nonempty string id")
    if seat not in RULES:
        raise RuntimeError(f"pending question {question_id} has unknown seat {seat!r}")
    if not isinstance(event, str) or not event:
        raise RuntimeError(f"pending question {question_id} lacks an event")
    if (
        not isinstance(actions, list)
        or not actions
        or any(not isinstance(action, str) or not action for action in actions)
        or len(set(actions)) != len(actions)
    ):
        raise RuntimeError(f"pending question {question_id} lacks distinct action ids")
    if not isinstance(opportunity, dict) or not isinstance(view, dict):
        raise RuntimeError(f"pending question {question_id} lacks public opportunity/view objects")
    if view.get("role") != seat:
        raise RuntimeError(f"pending question {question_id} public view role does not match its seat")
    try:
        assert_public_view({"role": seat, "view": view, "opportunity": opportunity}, seat)
    except AssertionError as exc:
        raise RuntimeError(f"pending question {question_id} is not public: {exc}") from exc
    return {
        "id": question_id,
        "seat": seat,
        "event": event,
        "actions": list(actions),
        "opportunity": opportunity,
        "view": view,
        "deadline": item.get("deadline"),
    }


def validate_poll(payload):
    if not isinstance(payload, dict):
        raise RuntimeError("LiveMatch poll result is not an object")
    active = payload.get("active")
    status = payload.get("status")
    round_status = payload.get("roundStatus")
    elapsed = payload.get("elapsed")
    questions = payload.get("questions")
    if questions == {}:
        # Roblox JSONEncode cannot distinguish an empty Lua array from an object.
        questions = []
    if type(active) is not bool or status not in LIVE_STATUSES or not isinstance(round_status, str):
        raise RuntimeError(f"LiveMatch poll metadata is invalid: {payload!r}")
    if not finite_number(elapsed) or not isinstance(questions, list):
        raise RuntimeError(f"LiveMatch poll payload is invalid: {payload!r}")
    return {
        "active": active,
        "matchId": payload.get("matchId"),
        "realtime": payload.get("realtime", False),
        "expired": list(payload.get("expired", [])),
        "status": status,
        "roundStatus": round_status,
        "elapsed": float(elapsed),
        "questions": [validate_question(item) for item in questions],
    }


def validate_submit(payload):
    if not isinstance(payload, dict) or type(payload.get("accepted")) is not bool:
        raise RuntimeError(f"LiveMatch submit result is invalid: {payload!r}")
    reason = payload.get("reason")
    if reason is not None and not isinstance(reason, str):
        raise RuntimeError(f"LiveMatch submit reason is invalid: {payload!r}")
    return payload["accepted"], reason


async def execute_server(call, studio_id, code):
    return await call("execute_luau", studio_id=studio_id, datamodel_type="Server", code=code)


async def poll_pending(call, studio_id, realtime=False):
    code = POLL_CODE % ("realtime" if realtime else "paused")
    return validate_poll(decode_json(await execute_server(call, studio_id, code), "LiveMatch poll result"))


async def submit_action(call, studio_id, question, action):
    text = await execute_server(call, studio_id, submit_code(question["id"], action))
    return validate_submit(decode_json(text, "LiveMatch submit result"))


def model_input(question):
    return {
        "availableActions": question["actions"],
        "publicView": question["view"],
        "opportunity": question["opportunity"],
        "replyContract": REPLY_CONTRACT,
    }


async def ask_one(model, question):
    last_error = None
    for attempt in range(2):
        try:
            answer = await asyncio.to_thread(
                model.ask,
                RULES[question["seat"]],
                model_input(question),
                question["actions"],
            )
            if answer["action"] not in question["actions"]:
                raise RuntimeError(f"model action {answer['action']!r} is not available")
            return answer
        except Exception as exc:
            last_error = exc
            if attempt == 0:
                await asyncio.sleep(0.2)
    raise RuntimeError(f"local model could not answer {question['id']} after a retry: {last_error}") from last_error


async def ask_all(model, questions):
    return await asyncio.gather(*(ask_one(model, question) for question in questions))


async def drive_direct(args):
    model = LocalLLM(args.port, args.model)
    async with connect() as call:
        print(f"[live-driver] connected to Studio {args.studio_id}; waiting for public seat questions", flush=True)
        waiting_logged = False
        while True:
            payload = await poll_pending(call, args.studio_id)
            if payload["realtime"]:
                raise RuntimeError("start a fresh match for local-direct")
            if not payload["active"]:
                if not waiting_logged:
                    print("[live-driver] no LiveMatch instance yet; start WatchLive in Studio", flush=True)
                    waiting_logged = True
                await asyncio.sleep(args.poll_interval)
                continue
            waiting_logged = False
            if payload["status"] == "failed":
                raise RuntimeError("LiveMatch reported failed; retry WatchLive after correcting the local driver/model")
            if payload["roundStatus"] in TERMINAL_ROUND_STATUSES:
                print(json.dumps({
                    "event": "finished",
                    "roundStatus": payload["roundStatus"],
                    "elapsed": payload["elapsed"],
                }, ensure_ascii=False), flush=True)
                return 0
            questions = payload["questions"]
            if not questions:
                await asyncio.sleep(args.poll_interval)
                continue

            print(f"[live-driver] answering {len(questions)} pending question(s)", flush=True)
            answers = await ask_all(model, questions)
            for question, answer in zip(questions, answers):
                accepted, reason = await submit_action(call, args.studio_id, question, answer["action"])
                if not accepted:
                    raise RuntimeError(f"LiveMatch rejected {question['id']} action {answer['action']}: {reason}")
                print(json.dumps({
                    "event": "decision",
                    "questionId": question["id"],
                    "seat": question["seat"],
                    "questionEvent": question["event"],
                    "action": answer["action"],
                    "intent": answer["intent"],
                    "assessment": answer["assessment"],
                    "inferenceSeconds": answer["inferenceSeconds"],
                }, ensure_ascii=False), flush=True)


def log(event, **fields):
    print(json.dumps(dict(event=event, **fields), ensure_ascii=False), flush=True)


def setup_choice(args, stack):
    folder = ROOT / "build" / "deciders"
    lower = play_nanojev.ChoiceProcess(folder / "d3", play_decider.__file__, folder / "d3-lite" / "model")
    stack.callback(lower.close)
    upper = {}
    cancelled = threading.Event()
    for seat in RULES:
        if args.preset == "worker-hierarchical":
            path = args.workers / seat
            box = stack.enter_context(play_worker.Mailbox(path))
            (path / "spec.md").write_text(play_agent.worker_brief(path, seat), encoding="utf-8")
            upper[seat] = box
        else:
            upper[seat] = play_agent.LocalModel(args.port, args.model)

    def plan(seat, request, recent):
        prompt = RULES[seat].partition(" Choose one available")[0] + (
            "\nReturn JSON objective and priorities in two brief phrases. No button names.")
        data = dict(seat=seat, current=request, recent=recent)
        schema = play_agent.obj(objective=play_agent.TEXT, priorities=play_agent.TEXT)
        start = time.monotonic()
        options = {"cancelled": cancelled} if args.workers else {}
        strategy = upper[seat].ask(prompt, data, schema, 192, **options)
        if cancelled.is_set():
            return None
        play_agent.validate(strategy, schema)
        log("plan", seat=seat, seconds=time.monotonic() - start, strategy=strategy)
        return strategy

    runtime = play_choice.ChoiceRuntime(None, "", True, plan, lower.score)
    stack.callback(runtime.close)
    stack.callback(cancelled.set)
    runtime.start(RULES)
    return runtime


async def drive_realtime(args):
    histories = {seat: [] for seat in RULES}
    next_update = {seat: 6 for seat in RULES}
    match = None
    expired = set()
    with ExitStack() as stack:
        runtime = setup_choice(args, stack)
        async with connect() as call:
            while True:
                before = time.monotonic()
                packet = await poll_pending(call, args.studio_id, True)
                received = time.monotonic()
                if not packet["active"]:
                    if match is not None:
                        raise RuntimeError("spectator exited")
                    await asyncio.sleep(0.25)
                    continue
                if not packet["realtime"] or packet["matchId"] is None:
                    raise RuntimeError("expected a new realtime-enabled Studio match")
                if match is None:
                    match = packet["matchId"]
                    started = received
                    initial = packet["elapsed"]
                    log("armed", preset=args.preset, elapsed=initial)
                if packet["matchId"] != match or packet["status"] == "failed":
                    raise RuntimeError("live match failed or changed")
                for token in packet["expired"]:
                    if token not in expired:
                        log("expired", questionId=token)
                        expired.add(token)
                if packet["roundStatus"] in TERMINAL_ROUND_STATUSES:
                    log("finished", status=packet["roundStatus"], elapsed=packet["elapsed"],
                        gameSeconds=packet["elapsed"] - initial, wallSeconds=received - started,
                        expired=len(expired))
                    return 0
                # Studio owns the simulation clock. Anchor each batch to its server sample.
                runtime.origin = received - packet["elapsed"]
                for q in sorted(packet["questions"], key=lambda item: item["deadline"]):
                    seat = q["seat"]
                    view = dict(q["view"])
                    view.pop("role")
                    at = view["elapsed"]
                    refresh = at >= next_update[seat]
                    if refresh:
                        next_update[seat] = at + 6
                    request = dict(role=seat, event=q["event"], actions=q["actions"], view=view,
                                   question=q["opportunity"]["prompt"], replan=refresh,
                                   epoch=view.get("segment"), budget=q["deadline"] - at)
                    turn = runtime.act(request, histories[seat])
                    sending = time.monotonic()
                    accepted, reason = await submit_action(call, args.studio_id, q, turn["action"])
                    if not accepted and reason not in {"unknown pending question", "the round is not running"}:
                        raise RuntimeError(reason)
                    actual = turn["action"] if accepted else "Wait"
                    histories[seat] = (histories[seat] + [dict(view=view, action=actual)])[-4:]
                    log("decision", questionId=q["id"], seat=seat, intended=turn["action"], action=actual,
                        elapsed=at, accepted=accepted, missedDeadline=turn["missedDeadline"] or not accepted,
                        cause=turn["deadlineCause"] or (None if accepted else "transport"),
                        strategy=turn["strategy"], inferenceSeconds=turn["inferenceSeconds"],
                        pollSeconds=received-before, submitSeconds=time.monotonic()-sending)


def port_number(value):
    try:
        port = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("port must be an integer") from exc
    if port < 1 or port > 65535:
        raise argparse.ArgumentTypeError("port must be in the range 1..65535")
    return port


def positive_seconds(value):
    try:
        seconds = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("poll interval must be a number") from exc
    if not math.isfinite(seconds) or seconds <= 0:
        raise argparse.ArgumentTypeError("poll interval must be positive")
    return seconds


def parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description="Drive a Tandem Rails Studio live spectator through the local constrained model.",
        epilog="Invocation: uv run games/tandem-rails/playtest/live_driver.py --studio-id ID",
    )
    parser.add_argument("--studio-id", required=True, metavar="ID", help="Studio instance id from play_studio.py list")
    parser.add_argument("--port", type=port_number, default=port_number(os.environ.get("KL_LLM_PORT", "18087")))
    parser.add_argument("--model", default="local", help="model name expected by the loopback server")
    parser.add_argument("--preset", choices=["local-direct", "local-hierarchical", "worker-hierarchical"],
                        default="local-hierarchical")
    parser.add_argument("--workers", type=Path, help="new directory for three Worker mailboxes")
    parser.add_argument("--poll-interval", type=positive_seconds, default=0.01, help="seconds between Server polls")
    args = parser.parse_args(argv)
    if not args.studio_id.strip():
        parser.error("--studio-id must not be empty")
    if (args.preset == "worker-hierarchical") != bool(args.workers):
        parser.error("--workers is required exclusively for worker-hierarchical")
    if args.workers:
        args.workers.mkdir(parents=True, exist_ok=False)
    return args


def main(argv=None):
    try:
        args = parse_args(argv)
        return asyncio.run(drive_direct(args) if args.preset == "local-direct" else drive_realtime(args))
    except KeyboardInterrupt:
        return 130
    except Exception as exc:
        print(f"live_driver: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
