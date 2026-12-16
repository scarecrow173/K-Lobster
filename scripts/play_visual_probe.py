"""Compare D3 on replayed seat diagrams and raw observations, not Studio frames."""
import argparse
import hashlib
import json
import math
import time
from pathlib import Path

import play_decider
from play_agent import load_visual
from play_contract import read
from play_nanojev import choice_input
from play_probe import restore


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("folder", "reference", "bundle", "output"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    meta = read(args.bundle / "model.verify.json")
    if meta.get("verified") is not True or not args.bundle.name.startswith("d3-"):
        parser.error("a trusted, verified D3 bundle is required")
    trial, cases = restore(args.folder, args.reference)
    visual = load_visual(args.folder)
    args.output.mkdir()
    predict = play_decider.load(args.bundle)
    rows = []
    for i, (request, reference) in enumerate(cases):
        path = args.output / f"{i:04}.png"
        visual.render(path, trial["variant"], request)
        role = request["role"]
        strategy = {"objective": trial["players"][role]["motive"]}
        raw = choice_input("", strategy, request)
        image = choice_input("", strategy, dict(request, view={}))
        image["images"] = [str(path.resolve())]
        pair = [("raw", raw), ("image", image)]
        for mode, payload in pair[::1 if i % 2 == 0 else -1]:
            start = time.perf_counter()
            probs = predict(payload)
            ms = (time.perf_counter() - start) * 1000
            if (set(probs) != set(request["actions"]) or not all(0 <= x <= 1 for x in probs.values())
                    or not math.isclose(sum(probs.values()), 1, abs_tol=1e-5)):
                raise ValueError(f"invalid probabilities at {i} ({mode})")
            rows.append(dict(index=i, mode=mode, role=role, event=request["event"], reference=reference,
                             selected=max(probs, key=probs.get), probabilities=probs, ms=ms,
                             budgetMs=request["budget"] * 1000))
    hashes = {name: hashlib.sha256((args.folder / name).read_bytes()).hexdigest()
              for name in ("agent.luau", "visual.py")}
    with (args.output / "results.json").open("x", encoding="utf-8") as out:
        json.dump(dict(reference=str(args.reference), model=meta["repo"], revision=meta["revision"],
                       hashes=hashes, rows=rows), out, allow_nan=False, indent=2)


if __name__ == "__main__":
    main()
