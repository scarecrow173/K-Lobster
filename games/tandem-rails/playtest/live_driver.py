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
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

sys.path.insert(0, str(ROOT / "scripts"))
import play_agent
import playtest
import studio_agent
from play_studio import connect
from seat_rules import RULES, assert_public_view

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
        "mode": payload.get("mode"),
        "opponent": payload.get("opponent"),
        "result": payload.get("result"),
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


class LiveExchange:
    """Translate the solo Studio spectator transport into an agent session."""
    driver = "agent-live"
    seat_rules = RULES
    sources = (Path(__file__), ROOT / "games/tandem-rails/src/shared/SeatDecisions.luau",
               ROOT / "games/tandem-rails/src/server/LiveMatch.luau")

    def __init__(self, args):
        self.args = args
        self.realtime = args.preset != "local-direct"
        self.previous = None
        if args.workers:
            self.worker_root = args.workers

    async def wait_match(self):
        print("Waiting for WatchLive (L) in Studio", flush=True)
        async with connect() as call:
            while True:
                packet = await poll_pending(call, self.args.studio_id)
                if packet['active'] and packet['matchId'] != self.previous and packet['roundStatus'] == 'Running':
                    if not packet['mode'] or packet['status'] != 'connecting':
                        raise RuntimeError('start a fresh WatchLive match with the current build')
                    return packet
                await asyncio.sleep(0.25)

    def __call__(self, driver, trial, act):
        packet = asyncio.run(self.wait_match()) if self.previous is not None else self.initial
        if (packet['mode'], packet['opponent']) != (trial['variant'], trial['opponent']):
            raise RuntimeError('retry requires the same mode and opponent')
        self.previous = packet['matchId']
        return asyncio.run(self.drive(act))

    async def drive(self, act):
        events = []
        next_update = {seat: 6 for seat in RULES}
        async with connect() as call:
            while True:
                packet = await poll_pending(call, self.args.studio_id, self.realtime)
                if not packet['active'] or packet['matchId'] != self.previous or packet['status'] == 'failed':
                    raise RuntimeError('live match exited, failed or changed')
                if packet['realtime'] != self.realtime:
                    raise RuntimeError('Studio clock does not match the requested preset')
                if packet['roundStatus'] in TERMINAL_ROUND_STATUSES:
                    result = packet['result']
                    events.extend(result['events'] or [])
                    result['events'] = sorted(events, key=lambda e: e['at'])
                    result['expired'] = packet['expired']
                    print(json.dumps(dict(event='finished', status=packet['roundStatus'], elapsed=packet['elapsed'],
                                          expired=len(packet['expired']))), flush=True)
                    return result
                if self.realtime:
                    act(dict(event='clock-sync', elapsed=packet['elapsed']))
                if not packet['questions']:
                    await asyncio.sleep(self.args.poll_interval)
                for q in sorted(packet['questions'], key=lambda item: item['deadline']):
                    seat = q['seat']
                    view = dict(q['view'], opportunity=q['opportunity'])
                    del view['role']
                    at = view['elapsed']
                    refresh = at >= next_update[seat]
                    if refresh:
                        next_update[seat] = at + 6
                    request = dict(role=seat, event=q['event'], actions=q['actions'], view=view,
                                   question=q['opportunity']['prompt'], replan=refresh,
                                   epoch=view.get('segment'), budget=q['deadline'] - at)
                    action = act(request)
                    events.append(dict(at=at, role=seat, kind='decisionInput', value=action))
                    accepted, reason = await submit_action(call, self.args.studio_id, q, action)
                    if not accepted:
                        if not self.realtime or reason not in {'unknown pending question', 'the round is not running'}:
                            raise RuntimeError(reason)
                        events.append(dict(at=at, role=seat, kind='transportRejected', value=action))
                    print(json.dumps(dict(event='decision', questionId=q['id'], seat=seat, action=action,
                                          elapsed=at, accepted=accepted)), flush=True)


def run(args):
    exchange = LiveExchange(args)
    exchange.initial = asyncio.run(exchange.wait_match())
    folder = Path(__file__).resolve().parent
    mode = exchange.initial['mode']
    args.opponent = exchange.initial['opponent']
    trials = list(playtest.plan(folder, playtest.read(folder / 'config.json'), mode))
    if not 0 <= args.trial < len(trials):
        raise ValueError('invalid trial index')
    trial = trials[args.trial]
    studio_agent.prepare_trial(args, folder, trial, playtest.read)
    run_name = f'live-{time.time_ns()}'
    options = playtest.create_parser().parse_args(['agent', 'tandem-rails', run_name, '--variant', mode,
        '--preset', args.preset, '--port', str(args.port), '--model', args.model, '--encoding', 'raw'])
    playtest.resolve_preset(options)
    if options.decision == 'choice':
        options.decider = ROOT / 'build/deciders/d3-lite'
    out = ROOT / 'captures/playtest/tandem-rails' / run_name
    print(out, trial['team'], flush=True)
    play_agent.run_agent(options, folder, trial, out, exchange)
    return 0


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
    parser.add_argument("--trial", type=int, default=10)
    parser.add_argument("--cat-persona", default="cat-regular")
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
        return run(args)
    except KeyboardInterrupt:
        return 130
    except Exception as exc:
        print(f"live_driver: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
