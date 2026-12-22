"""Line-delimited UTF-8 transport for interactive Lune drivers."""
import json
import runpy
import subprocess

def exchange(driver, trial, on_request):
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
