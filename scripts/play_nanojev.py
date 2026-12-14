"""Persistent offline Choice adapter for C-Tianyu/NanoJev unified-games-v1."""
import hashlib
import json
import subprocess
import sys
import threading
from pathlib import Path

from play_contract import describe


WEIGHTS = "f68c47d66998231b86b7e91b4ed5e82ae23acf104c8b7cd6d165c3ac7b7ffe1b"


def predict(model, payload):
    result = model.predict(payload)
    execution = result["execution"]
    if (execution["forward_passes"] != 1 or execution["autoregressive_decode_steps"] != 0
            or execution["network_model_calls"] != 0):
        raise RuntimeError("expected one local Choice forward pass")
    return result["states"][0]["answers"]["action"]["probabilities"]


def serve(directory):
    # Use the upstream inference implementation from the explicitly selected checkout.
    sys.path.insert(0, str(directory / "source" / "scripts"))
    from predict_toy_decisions import DecisionPredictor

    model = DecisionPredictor(directory, device_name="cuda:0", precision="bf16")
    warmup = dict(type="choice", instructions="Select one.", criteria={"A": "first", "B": "second"})
    predict(model, {"states": [dict(id="warmup", state="Initialization", questions={"action": warmup})]})
    print("ready", flush=True)
    for line in sys.stdin.buffer:
        print(json.dumps(predict(model, json.loads(line)), allow_nan=False), flush=True)


def choice_input(rules, strategy, request):
    state = dict(role=request["role"], event=request["event"], strategy=strategy, **request["view"])
    question = dict(type="choice", instructions=request["question"],
                    criteria={a: request.get("criteria", {}).get(a, a) for a in request["actions"]})
    observed = describe(request, strategy) if request.get("semantic") else json.dumps(state, ensure_ascii=False)
    return dict(state=observed, questions=dict(action=question))


class ChoiceProcess:
    def __init__(self, directory, script, model):
        python = directory / "venv" / ("Scripts/python.exe" if sys.platform == "win32" else "bin/python")
        self.lock = threading.Lock()
        self.process = subprocess.Popen([str(python), str(script), str(model.resolve())],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        if self.process.stdout.readline().strip() != b"ready":
            self.close()
            raise RuntimeError("Choice process initialization failed")

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()

    def score(self, rules, strategy, request):
        payload = dict(states=[dict(id="turn", **choice_input(rules, strategy, request))])
        with self.lock:
            self.process.stdin.write(json.dumps(payload).encode() + b"\n")
            self.process.stdin.flush()
            return json.loads(self.process.stdout.readline())


class NanoJev(ChoiceProcess):
    def __init__(self, directory):
        model = directory / "model"
        with (model / "best.safetensors").open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != WEIGHTS:
                raise ValueError("expected NanoJev unified-games-v1 best.safetensors")
        super().__init__(directory, __file__, model)


if __name__ == "__main__":
    serve(Path(sys.argv[1]))
