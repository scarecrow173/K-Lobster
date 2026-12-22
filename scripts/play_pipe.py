"""Line-delimited UTF-8 transport for interactive Lune drivers."""
import json
import math
import runpy
import subprocess

CONTROLLERS = {"agent", "fixed-policy", "recorded", "cpu"}
RECORDING_KEYS = {"at", "seat", "action"}


def validate_session(trial):
    controllers = trial.get("controllers")
    if controllers is None:
        return
    if not isinstance(controllers, dict) or not controllers:
        raise ValueError("trial controllers must be a nonempty role mapping")
    values = list(controllers.values())
    unknown = sorted({value for value in values if isinstance(value, str)} - CONTROLLERS)
    if (unknown or any(not isinstance(value, str) for value in values)
            or any(not isinstance(role, str) or not role for role in controllers)):
        raise ValueError(f"unsupported seat controllers: {unknown or controllers}")
    players = trial.get("players")
    if not isinstance(players, dict):
        raise ValueError("trial players must be a role mapping")
    missing = sorted(role for role, controller in controllers.items()
                     if controller != "cpu" and role not in players)
    if missing:
        raise ValueError(f"missing noncpu player profiles: {missing}")

    recording = trial.get("recording", [])
    if not isinstance(recording, list):
        raise ValueError("trial recording must be a list")
    last = 0.0
    for item in recording:
        if not isinstance(item, dict) or set(item) != RECORDING_KEYS:
            raise ValueError("recording entries must contain exactly at, seat and action")
        at = item["at"]
        if (type(at) not in (int, float) or not math.isfinite(at) or at < 0
                or at + 1e-9 < last):
            raise ValueError("recording times must be finite, nonnegative and ordered")
        if not isinstance(item["seat"], str) or not isinstance(item["action"], str) or not item["action"]:
            raise ValueError("recording seats and actions must be strings")
        if controllers.get(item["seat"]) != "recorded":
            raise ValueError(f"recording seat is not recorded: {item['seat']}")
        last = float(at)


def exchange(driver, trial, on_request):
    validate_session(trial)
    protocol = driver.with_name("seat_protocol.py")
    if protocol.is_file():
        on_request = runpy.run_path(str(protocol))["bind"](trial, on_request)
    players = json.dumps(trial["players"], ensure_ascii=True, separators=(",", ":"))
    args = ["lune", "run", str(driver), trial["variant"], players, str(trial["offset"]), trial.get("intro", "")]
    if "controllers" in trial:
        args.extend([
            json.dumps(trial["controllers"], ensure_ascii=True, separators=(",", ":")),
            json.dumps(trial.get("recording", []), ensure_ascii=True, separators=(",", ":")),
            trial.get("opponent") or "",
        ])
    with subprocess.Popen(
        args,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    ) as child:
        try:
            for line in child.stdout:
                message = json.loads(line.decode("utf-8"))
                if "result" in message:
                    child.stdin.close()
                    if child.wait(timeout=10):
                        raise RuntimeError("Lune failed")
                    return message["result"]
                action = on_request(message)
                child.stdin.write((action + "\n").encode("utf-8"))
                child.stdin.flush()
            raise RuntimeError("Lune closed before the final result")
        finally:
            if child.poll() is None:
                child.kill()
