"""Freeze complete Direct runs for later evaluation without exporting seat answers."""
import argparse
import hashlib
import json
from pathlib import Path

from play_contract import read


def record(root, path):
    relative = path.resolve().relative_to(root.resolve())
    if len(relative.parts) != 4 or relative.parts[2] != "agent":
        raise ValueError(f"expected <game>/<run>/agent/<trial> under {root}")
    report = read(path / "assessment.json")
    identity = report["identity"]
    trial = identity["trial"]
    team = trial["team"]
    if (identity["decision"] != "direct" or identity["brain"] not in ("worker", "local")
            or trial["id"] != relative.name or not team or team.keys() != report["seats"].keys()):
        raise ValueError(f"expected a completed Direct trial: {path}")
    files = ["assessment.json", "result.json"]
    for role in team:
        name = f"{role}.jsonl"
        if Path(name).name != name:
            raise ValueError("invalid seat name")
        with (path / name).open("rb") as stream:
            count = sum(1 for line in stream if line.strip())
        if not count or count != report["turns"][role]:
            raise ValueError(f"incomplete seat log: {path / name}")
        files.append(name)
    hashes = {}
    for name in files:
        with (path / name).open("rb") as stream:
            hashes[name] = hashlib.file_digest(stream, "sha256").hexdigest()
    return dict(path=relative.as_posix(), game=relative.parts[0], team=team, variant=trial["variant"],
                brain=identity["brain"], protocol=identity["protocol"], sha256=hashes)


def partition(root, development, reserved):
    groups = {}
    result = {"development": [], "reserved": []}
    for split, paths in zip(result, (development, reserved)):
        for path in paths:
            item = record(root, path)
            # Keep every offset, variant and controller for the same ordered team together.
            key = item["game"], tuple(sorted(item["team"].items()))
            if groups.setdefault(key, split) != split:
                raise ValueError(f"team appears on both sides: {key}")
            result[split].append(item)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--development", nargs="+", type=Path, required=True)
    parser.add_argument("--reserved", nargs="+", type=Path, required=True)
    args = parser.parse_args()
    manifest = partition(Path("captures/playtest"), args.development, args.reserved)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("x", encoding="utf-8") as stream:
        json.dump(manifest, stream, indent=2, ensure_ascii=False)


if __name__ == "__main__":
    main()
