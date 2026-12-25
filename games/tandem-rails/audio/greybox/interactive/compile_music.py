# /// script
# requires-python = ">=3.11"
# dependencies = ["mido==1.3.3", "numpy>=1.26"]
# ///
"""Build the local Studio/Lune catalogue. Never writes to Roblox Cloud."""

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

import mido
import numpy as np
sys.dont_write_bytecode = True
import verify

ROOT = Path(__file__).resolve().parent
OUTPUT = ROOT.parents[2] / "src/shared/RhythmMusic.luau"
ASSETS = {}


def clip(path, impact=0):
    with wave.open(str(path)) as sound:
        assert sound.getframerate() == verify.RATE and sound.getsampwidth() == 2, path
        duration = sound.getnframes() / verify.RATE
        assert 0 <= impact < duration, path
    name = hashlib.sha256(path.read_bytes()).hexdigest()[:16] + ".wav"
    ASSETS[name] = path
    return dict(asset="rbxasset://sounds/k-lobster-greybox/" + name, duration=duration, impact=impact)


def studio_stems(key, data, directory):
    """Keep independent players while matching the stereo image of the approved mix."""
    frames = data["frames"]
    stems = {}
    total = np.zeros((frames, 2), dtype=np.int32)
    for layer in verify.DATA["layers"]:
        name = layer["id"]
        mono = verify.pcm(data["stems"][name], frames, 1)
        path = directory / f"{key}-{name}.wav"
        with wave.open(str(path), "wb") as out:
            out.setnchannels(2)
            out.setsampwidth(2)
            out.setframerate(verify.RATE)
            for offset in range(0, frames, verify.RATE):
                stereo = np.rint(mono[offset:offset + verify.RATE] * layer["gainLR"])
                if not (stereo.min() >= -32768 and stereo.max() <= 32767):
                    raise ValueError(f"Clipping in {key}/{name} at frame {offset}")
                out.writeframesraw(stereo.astype("<i2").tobytes())
        total += verify.pcm(path, frames, 2)
        stems[name] = clip(path)
    # Three independently rounded layers plus rounding of the preview itself.
    error = int(np.abs(total - verify.pcm(data["mix"], frames, 2)).max())
    if error > 2:
        raise ValueError(f"{key}: stereo stems differ from preview by {error} PCM units")
    print(f"{key}: stereo reconstruction max error {error} PCM units")
    return stems


def track(key, data, switches, directory):
    mid = mido.MidiFile(ROOT / data["midi"])
    sections = []
    ticks = 0
    for event in mid.tracks[0]:
        ticks += event.time
        if event.type == "set_tempo":
            tempo = event.tempo
        elif event.type == "key_signature":
            signature = event.key
        elif event.type == "marker":
            meta = data["sections"][len(sections)]
            sections.append(dict(beat=ticks // mid.ticks_per_beat, seconds=meta["frame"] / verify.RATE,
                                 period=tempo / 1_000_000, key=signature, id=event.text, energy=meta["energy"]))
    assert ticks % mid.ticks_per_beat == 0
    return dict(title=data["title"], beats=ticks // mid.ticks_per_beat, sections=sections,
                stems=studio_stems(key, data, directory),
                **switches.get(key, {}))


def luau(obj):
    if isinstance(obj, dict):
        return "{" + ",".join(f'[{luau(k)}]={luau(v)}' for k, v in obj.items()) + "}"
    if isinstance(obj, list):
        return "{" + ",".join(map(luau, obj)) + "}"
    return json.dumps(obj, ensure_ascii=False)


def check_effect(path, spec):
    """Measure the impact on the delivered stereo PCM, including any pickup."""
    with wave.open(str(path)) as sound:
        assert sound.getnchannels() == 2 and sound.getframerate() == verify.RATE and sound.getsampwidth() == 2, path
        samples = np.frombuffer(sound.readframes(sound.getnframes()), dtype="<i2").reshape(-1, 2).astype(float)
    peak = np.max(np.abs(samples))
    assert 0 < peak < 32767, f"{path}: silent or clipped effect"
    if spec["policy"] == "loop":
        assert spec["impactMs"] is None, f"{path}: loops do not have a single impact"
        seam = np.abs(samples[0] - samples[-1])
        assert np.all(seam <= np.abs(np.diff(samples, axis=0)).max(axis=0)), f"{path}: discontinuous loop"
    else:
        width = verify.RATE // 1000
        assert len(samples) % width == 0, f"{path}: trim to whole milliseconds"
        energy = np.mean(samples.reshape(-1, width * 2) ** 2, axis=1)
        impact = int(np.argmax(energy))
        assert spec["impactMs"] == impact, f"{path}: set impactMs to {impact} (peak 1 ms RMS)"


def check_palettes(palettes, effects):
    contacts = dict(tapA="immediate", tapB="immediate", cooperation="beat", relay="beat", burst="bar", miss="immediate")
    holds = dict(hold="loop", release="immediate", switch="immediate", retrigger="immediate")
    used = {}
    for song, palette in palettes.items():
        roles = contacts if song == "g1" else contacts | holds
        for role, policy in roles.items():
            key = palette.get(role)
            assert key in effects, f"{song}/{role}: missing effect {key}"
            effect = effects[key]
            assert effect["policy"] == policy, f"{song}/{role}: expected {policy}"
            if policy == "beat":
                assert effect["minLeadBeats"] == 1, f"{song}/{role}: use the following beat for replies"
            if policy == "bar":
                assert effect["minLeadBeats"] == 0, f"{song}/{role}: use the next bar line"
            asset = effect["asset"]
            assert asset not in used, f"{song}/{role} reuses {used.get(asset)}"
            used[asset] = f"{song}/{role}"
        assert -12 <= palette["cooperationGainDb"] <= 0, song


def main(directory):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--studio", type=Path, help="Live RobloxStudioBeta.exe path for local preview")
    parser.add_argument("--write", action="store_true", help="Update the checked-in catalogue")
    args = parser.parse_args()
    verify.main()
    fx = json.loads((ROOT.parent / "sfx.json").read_text(encoding="utf-8"))
    assert fx["sampleRate"] == verify.RATE, "unexpected effects sample rate"
    effects = {}
    for name, spec in fx["effects"].items():
        path = ROOT.parent / spec["file"]
        check_effect(path, spec)
        row = clip(path, (spec["impactMs"] or 0) / 1000)
        assert round(row["duration"] * 1000) == spec["durationMs"], name
        assert spec["policy"] in {"immediate", "beat", "bar", "cue", "loop"}, name
        row["policy"] = spec["policy"]
        if spec["policy"] in {"beat", "bar"}:
            row["grid"] = 1 if spec["policy"] == "beat" else 4
            row["minLeadBeats"] = spec.get("minLeadBeats", 0)
        if "speedUpFromBpm" in spec:
            assert spec["policy"] == "beat" and spec["speedUpFromBpm"] > 0, name
            row["speedUpFromBpm"] = spec["speedUpFromBpm"]
        effects[name] = row
    tracks = {key: track(key, data, fx["tracks"], directory) for key, data in verify.DATA["tracks"].items()}
    assert tracks.keys() == fx["tracks"].keys(), "assign tap and cooperation sounds to every song"
    check_palettes(fx["tracks"], effects)
    source = "--!strict\n-- Generated by audio/greybox/interactive/compile_music.py --write\nreturn " + luau(
        dict(sampleRate=verify.RATE, tracks=tracks, effects=effects,
             layers=[layer["id"] for layer in verify.DATA["layers"]],
             vertical=verify.DATA["vertical"], junction=verify.DATA["junction"]))
    # A line nested in a table can exceed the limit only after StyLua has
    # indented its parent. A clean rebuild must also pass the repo formatter.
    code = source
    for _ in range(4):
        formatted = subprocess.run(["mise", "exec", "--", "stylua", "-"], input=code, capture_output=True,
                                   check=True, encoding="utf-8").stdout
        if formatted == code:
            break
        code = formatted
    else:
        raise SystemExit("StyLua did not reach a stable layout for the music catalogue")
    if args.write:
        OUTPUT.write_text(code, encoding="utf-8", newline="\n")
    elif OUTPUT.read_text(encoding="utf-8") != code:
        raise SystemExit("Stale RhythmMusic.luau. Review the MIDI and rerun with --write.")
    if args.studio:
        exe = args.studio.resolve(strict=True)
        if exe.name.lower() != "robloxstudiobeta.exe" or not exe.is_file():
            raise SystemExit("Expected the path of RobloxStudioBeta.exe")
        sounds = (exe.parent / "content/sounds").resolve(strict=True)
        dest = sounds / "k-lobster-greybox"
        dest.mkdir(exist_ok=True)
        if dest.resolve() != dest:
            raise SystemExit("Expected a local preview directory")
        for name, path in ASSETS.items():
            target = dest / name
            if not target.exists():
                with path.open("rb") as src, target.open("xb") as out:
                    shutil.copyfileobj(src, out)
            if target.is_symlink() or target.read_bytes() != path.read_bytes():
                raise SystemExit(f"Conflicting asset at {target}")
        print(f"Verified {len(ASSETS)} local WAVs in {dest}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        main(Path(temp))
