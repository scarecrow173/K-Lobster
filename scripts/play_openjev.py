import json
import sys
from contextlib import redirect_stdout
from pathlib import Path

from play_nanojev import ChoiceProcess


class OpenJev(ChoiceProcess):
    def __init__(self, directory):
        model = directory / "model"
        if not (model / "manifest.json").is_file():
            raise ValueError("expected local OpenJev model/manifest.json")
        super().__init__(directory, __file__, model)


def serve(model):
    from openjev.runtime.engine import DecisionEngine
    engine = DecisionEngine(str(model), execution_mode="expanded")
    for size in (3, 4, 5):
        criteria = {str(i): f"choice {i}" for i in range(size)}
        engine.predict(dict(state="Initialization. " * 32, questions=dict(action=dict(type="choice", instructions="Select one.", criteria=criteria))))
    print("ready", file=sys.__stdout__, flush=True)
    for line in sys.stdin.buffer:
        item, = json.loads(line)["states"]
        reply = engine.predict(dict(state=item["state"], questions=item["questions"]))
        print(json.dumps(reply["answers"]["action"]["probabilities"], allow_nan=False), file=sys.__stdout__, flush=True)


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        serve(Path(sys.argv[1]))
