# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""Continuous real Studio screen frames to an image-capable Worker and AgentBridge input."""
import argparse
import asyncio
import json
import math
import re
import sys
import time
import uuid
from pathlib import Path

from play_agent import TEXT, WorkerModel, obj
from play_studio import connect
from play_worker import Mailbox

TERMINAL_STATUSES = {"Clear", "Failed"}
RUNNING = "Running"
ACTION_SCHEMA = obj(action=TEXT, intent=TEXT)
CONTROLS = {'Front': 'Jump Guard PingLeft PingCenter PingRight ChooseRisk ChooseSteady ChooseRecover'.split(),
            'Rear': 'Left Right PingJump PingGuard PreferRisk PreferSteady PreferRecover'.split()}
SLUG = re.compile(r"[A-Za-z0-9_-]+\Z")
IDENTIFIER = re.compile(r"[A-Za-z][A-Za-z0-9_]*\Z")

CONTROL_GUIDE = """Static tandem-rails control names, for reference only:
Front movement/defense: Jump, Guard, PingLeft, PingCenter, PingRight.
Front route decision: ChooseRisk, ChooseSteady, ChooseRecover.
Rear movement/signals: Left, Right, PingJump, PingGuard.
Rear route preference: PreferRisk, PreferSteady, PreferRecover.
The visible HUD decides which subset is currently meaningful. These are control names, not a policy.
"""


def quote(value):
    return json.dumps(value, ensure_ascii=False)


def write_json(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False), encoding="utf-8")
    temp.replace(path)


def append_jsonl(path, row):
    with path.open("a", encoding="utf-8") as stream:
        print(json.dumps(row, ensure_ascii=False, allow_nan=False), file=stream)


def worker_prompt(role):
    return f"""Play only the {role} seat in this live Roblox Studio round. You are a player, not a developer.
Open the exact PNG in the question with view_image before answering. The image is your observation.
Choose the next input yourself from the visible situation. The harness never chooses, completes, corrects,
or falls back to a fixed action. Do not inspect repository files, game code, logs, partner state, or hidden state.
Return JSON action and a short public intent in Japanese. Use Wait when no press is useful. Otherwise action
must be the internal control name for the intended visible gameplay control. Presses are momentary.
{CONTROL_GUIDE}"""


def worker_spec(path, role):
    command = f'python scripts/play_worker.py "{path.as_posix()}"'
    return f"""Play as the {role} seat in one live Roblox Studio round until done, then report via worker_done.
You are a player, not a developer. Read only your own questions using this command from the repository root:
{command}
Every question names one real Studio PNG frame. Open that exact image with view_image before answering.
Choose every answer yourself from the visible frame. The harness has no fixed choice and no fallback policy.
Do not automate choices, inspect files or code, ask another model, communicate outside the game, launch other
workers, run tests, open Studio, edit the repository, or read partner traces. Live numeric state is intentionally
not included in questions.
{CONTROL_GUIDE}
For an action reply run this with the actual id, action and short Japanese public intent:
{command} ID ACTION "INTENT"
Use Wait when no input is useful. Each reply waits for your next question. Use a long timeout and read the same
process output if backgrounded. Never resend a response on timeout. When done=true, report your experience,
outcome and any problems. failed=true means interrupted, not completion. On error report it rather than inventing results.
"""


def valid_simple(value, pattern, label):
    if not pattern.fullmatch(value or ""):
        raise ValueError(f"invalid {label}")


def output_root(args):
    valid_simple(args.run, SLUG, "run")
    valid_simple(args.role, SLUG, "role")
    base = Path(args.out) if args.out else Path("captures/play_screen")
    root = base / args.run / args.role
    if root.exists() and any(root.iterdir()):
        raise ValueError(f"{root} is not empty; choose a new run or output directory")
    root.mkdir(parents=True, exist_ok=True)
    (root / "frames").mkdir(exist_ok=True)
    return root


def execute_call(call, client, code):
    return call("execute_luau", studio_id=client, datamodel_type="Client", code=code)


async def read_state(call, client, view_name):
    code = (
        "local r=game.ReplicatedStorage; "
        "local bridge=r:FindFirstChild(\"__K_LOBSTER_AGENT\"); "
        "assert(bridge,\"missing AgentBridge\"); "
        "bridge:Invoke(\"observe\"); "
        f"local view=r.{view_name}:Invoke(); "
        "return game.HttpService:JSONEncode({player=game.Players.LocalPlayer.Name,view=view})"
    )
    text = await execute_call(call, client, code)
    try:
        payload = json.loads(text)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"client state was not JSON: {text[:160]!r}") from exc
    return parse_state(payload)


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def parse_state(payload):
    if not isinstance(payload, dict) or not isinstance(payload.get("view"), dict):
        raise RuntimeError("client state lacks player/view")
    player = payload.get("player")
    view = payload["view"]
    role = view.get("role")
    status = view.get("status")
    elapsed = view.get("elapsed")
    solo = view.get("solo")
    if (not isinstance(player, str) or not player.strip() or not isinstance(role, str) or not role
            or not isinstance(status, str) or not status or not finite_number(elapsed) or type(solo) is not bool):
        raise RuntimeError(f"invalid client state: {json.dumps(payload, ensure_ascii=False)[:240]}")
    return dict(player=player, role=role, status=status, elapsed=float(elapsed), solo=solo,
                mode=view.get("mode"), view=view)


def state_summary(state):
    return dict(player=state["player"], role=state["role"], status=state["status"],
                elapsed=round(state["elapsed"], 3), solo=state["solo"], mode=state["mode"])


def terminal(state):
    return state["status"] in TERMINAL_STATUSES


def require_running(state, context):
    if terminal(state):
        raise RuntimeError(f"{context}: round already terminal: {state['status']}")
    if state["status"] != RUNNING:
        raise RuntimeError(f"{context}: expected a running live round, got {state['status']}")


def check_preflight(state, role, expected_player=None):
    if state["role"] != role:
        raise RuntimeError(f"preflight role mismatch: client is {state['role']}, not {role}")
    if state["solo"]:
        raise RuntimeError("preflight rejected a solo seat")
    if expected_player and state["player"] != expected_player:
        raise RuntimeError(f"preflight player mismatch: client is {state['player']}, not {expected_player}")
    require_running(state, "preflight")


def same_live_round(before, after):
    if after["player"] != before["player"]:
        return False, "stale-player"
    if after["role"] != before["role"]:
        return False, "stale-role"
    if after["solo"]:
        return False, "seat-became-solo"
    if terminal(after):
        return False, "terminal"
    if after["status"] != RUNNING or before["status"] != RUNNING:
        return False, "not-running"
    if after["mode"] != before["mode"]:
        return False, "round-mode-changed"
    # There is no unique round id in the current client view. Backwards clock or coin count is reset evidence;
    # coins are monotonic in the current round rules. This still cannot prove identity after a long worker delay.
    if after["elapsed"] + 0.05 < before["elapsed"]:
        return False, "round-clock-reset"
    before_coins = before["view"].get("coins")
    after_coins = after["view"].get("coins")
    if finite_number(before_coins) and finite_number(after_coins) and after_coins < before_coins:
        return False, "round-coins-reset"
    return True, "same"


async def bridge_dispatch(call, client, action, value):
    literal = "true" if value else "false"
    code = (
        "local r=game.ReplicatedStorage; local bridge=r.__K_LOBSTER_AGENT; "
        f"return game.HttpService:JSONEncode({{accepted=bridge:Invoke(\"dispatch\",{quote(action)},{literal})}})"
    )
    text = await execute_call(call, client, code)
    try:
        accepted = json.loads(text).get("accepted")
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"dispatch result was not JSON: {text[:160]!r}") from exc
    if type(accepted) is not bool:
        raise RuntimeError(f"invalid dispatch result: {text[:160]!r}")
    return accepted


async def capture_frame(call, client, path, run, role, index):
    capture_id = f"KL-screen-{run}-{role}-{index}-{uuid.uuid4().hex}"
    data = await call("screen_capture", studio_id=client, capture_id=capture_id)
    if not isinstance(data, bytes) or not data:
        raise RuntimeError("screen_capture did not return image bytes")
    path.write_bytes(data)


def question_data(role, index, image):
    return dict(role=role, frame=index, image=str(image.resolve()))


async def release_button(call, client, action, attempts=3):
    errors = []
    for attempt in range(1, attempts + 1):
        try:
            if await bridge_dispatch(call, client, action, False):
                return True, attempt, None
            errors.append("release rejected")
        except Exception as exc:
            errors.append(str(exc))
        if attempt < attempts:
            await asyncio.sleep(0.05)
    return False, attempts, "; ".join(errors)


async def dispatch_answer(call, client, action, hold):
    press_error = None
    pressed = False
    try:
        pressed = await bridge_dispatch(call, client, action, True)
        if pressed and hold > 0:
            await asyncio.sleep(hold)
    except Exception as exc:
        press_error = str(exc)

    release_needed = pressed or press_error is not None
    released, release_attempts, release_error = await release_button(call, client, action)
    result = dict(pressed=pressed, released=released, releaseAttempted=True, releaseAttempts=release_attempts)
    if press_error:
        result["pressError"] = press_error
    if release_needed and not released:
        result["releaseError"] = release_error or "release failed"
    return result


async def run_screen(call, model, args, root):
    trace = root / "actions.jsonl"
    frames_done = 0
    stop_reason = "frame-limit"
    try:
        preflight = await read_state(call, args.client, args.view)
        check_preflight(preflight, args.role, args.player)
        identity = {k: preflight[k] for k in ("player", "role")}
        write_json(root / "preflight.json", dict(client=args.client, role=args.role, run=args.run,
                                                  state=state_summary(preflight)))
        append_jsonl(trace, dict(type="preflight", client=args.client, run=args.run,
                                 role=args.role, state=state_summary(preflight)))
        prompt = worker_prompt(args.role)

        for index in range(1, args.frames + 1):
            current = await read_state(call, args.client, args.view)
            if terminal(current):
                stop_reason = "terminal"
                append_jsonl(trace, dict(type="stop", reason=stop_reason, frame=index,
                                         state=state_summary(current)))
                break
            require_running(current, f"frame {index}")
            if (current["player"], current["role"]) != (identity["player"], identity["role"]):
                stop_reason = "stale-role"
                append_jsonl(trace, dict(type="refusal", reason=stop_reason, frame=index,
                                         state=state_summary(current)))
                break

            image = root / "frames" / f"{index:04}.png"
            await capture_frame(call, args.client, image, args.run, args.role, index)
            append_jsonl(trace, dict(type="frame", frame=index, image=image.relative_to(root).as_posix(),
                                     state=state_summary(current)))
            frames_done += 1

            started = time.monotonic()
            answer = await asyncio.to_thread(
                model.ask, prompt, question_data(args.role, index, image), ACTION_SCHEMA, 128, temperature=0.6
            )
            inference = round(time.monotonic() - started, 3)
            action = answer["action"]
            intent = answer["intent"]
            append_jsonl(trace, dict(type="answer", frame=index, action=action, intent=intent,
                                     inferenceSeconds=inference))

            if action == "Wait":
                append_jsonl(trace, dict(type="dispatch", frame=index, action=action, skipped="wait"))
                continue
            if action not in CONTROLS.get(args.role, ()):
                append_jsonl(trace, dict(type="refusal", frame=index, action=action,
                                         reason="invalid-action-name"))
                continue

            latest = await read_state(call, args.client, args.view)
            same, reason = same_live_round(current, latest)
            if not same:
                append_jsonl(trace, dict(type="refusal", frame=index, action=action,
                                         reason=reason, state=state_summary(latest)))
                if reason in ("terminal", "stale-role", "stale-player"):
                    stop_reason = "terminal" if reason == "terminal" else "stale-role"
                    break
                continue

            outcome = await dispatch_answer(call, args.client, action, args.hold)
            row = dict(type="dispatch", frame=index, action=action, **outcome)
            append_jsonl(trace, row)
            if outcome.get("pressError"):
                raise RuntimeError(f"press failed after release attempt: {outcome['pressError']}")
            if outcome.get("releaseError"):
                raise RuntimeError(f"release failed: {outcome['releaseError']}")
        write_json(root / "summary.json", dict(client=args.client, player=identity["player"], role=args.role,
                                               run=args.run, frames=frames_done, stopReason=stop_reason))
        return dict(frames=frames_done, stopReason=stop_reason)
    except Exception as exc:
        append_jsonl(trace, dict(type="error", error=str(exc)))
        write_json(root / "summary.json", dict(client=args.client, role=args.role, run=args.run,
                                               frames=frames_done, stopReason="error", error=str(exc)))
        raise


async def command(args):
    valid_simple(args.view, IDENTIFIER, "view name")
    root = output_root(args)
    worker_root = root / "worker"
    with Mailbox(worker_root) as box:
        (box.path / "spec.md").write_text(worker_spec(box.path, args.role), encoding="utf-8")
        model = WorkerModel(box)
        async with connect() as call:
            result = await run_screen(call, model, args, root)
    print(json.dumps(dict(output=str(root), **result), ensure_ascii=False))


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("client", help="explicit Studio client id")
    parser.add_argument("role", help="explicit seat role to confirm and play")
    parser.add_argument("run", help="explicit output run name")
    parser.add_argument("--frames", type=int, required=True, help="maximum frames to sample; positive and at most 240")
    parser.add_argument("--player", required=True, help="expected LocalPlayer name for preflight")
    parser.add_argument("--out", help="base output directory; default captures/play_screen")
    parser.add_argument("--view", default="TandemView", help="client view BindableFunction name")
    parser.add_argument("--hold", type=float, default=0.05, help="seconds to hold an accepted button, 0..1")
    args = parser.parse_args(argv)
    if not args.client.strip():
        parser.error("empty client id")
    if not args.player.strip():
        parser.error("empty player")
    if not 1 <= args.frames <= 240:
        parser.error("--frames must be 1..240")
    if not math.isfinite(args.hold) or not 0 <= args.hold <= 1:
        parser.error("--hold must be 0..1 seconds")
    return args


def main(argv=None):
    try:
        asyncio.run(command(parse_args(argv)))
    except Exception as exc:
        print(f"play_screen: {exc}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
