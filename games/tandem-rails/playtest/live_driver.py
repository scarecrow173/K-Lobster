# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""Drive a Tandem Rails Studio live spectator through the local model only.

Start WatchLive in a Studio Server session, then run this from the repository root:

    uv run games/tandem-rails/playtest/live_driver.py --studio-id ID

The driver keeps one persistent local Studio MCP connection. It polls only the
public pending seat questions exposed by LiveMatch in the Server datamodel,
asks the loopback llama.cpp/OpenAI-compatible model through
llm_match.LocalLLM.ask, and submits the validated action id back to the module.
Questions stay pending while no driver is attached, so a driver started late
still receives the first question. No remote URLs, cloud service, or gameplay
network remote is used.
"""
import argparse
import asyncio
import json
import math
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from scripts.play_studio import connect
from llm_match import LocalLLM, RULES, assert_public_view

TERMINAL_ROUND_STATUSES = {"Clear", "Failed"}
LIVE_STATUSES = {"connecting", "live", "failed"}
POLL_CODE = (
    "local driver=game.ServerScriptService.TandemRailsServer:FindFirstChild('LiveDriver'); "
    "return game.HttpService:JSONEncode(if driver then driver:Invoke() else "
    "{active=false,status='connecting',roundStatus='',elapsed=0,questions={}})"
)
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


async def poll_pending(call, studio_id):
    return validate_poll(decode_json(await execute_server(call, studio_id, POLL_CODE), "LiveMatch poll result"))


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


async def drive(args):
    model = LocalLLM(args.port, args.model)
    async with connect() as call:
        print(f"[live-driver] connected to Studio {args.studio_id}; waiting for public seat questions", flush=True)
        waiting_logged = False
        while True:
            payload = await poll_pending(call, args.studio_id)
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
    parser.add_argument("--poll-interval", type=positive_seconds, default=0.2, help="seconds between Server polls")
    args = parser.parse_args(argv)
    if not args.studio_id.strip():
        parser.error("--studio-id must not be empty")
    return args


def main(argv=None):
    try:
        return asyncio.run(drive(parse_args(argv)))
    except KeyboardInterrupt:
        return 130
    except Exception as exc:
        print(f"live_driver: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
