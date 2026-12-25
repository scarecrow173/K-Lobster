# /// script
# requires-python = ">=3.11"
# dependencies = ["mido==1.3.3", "numpy>=1.26"]
# ///
"""Check the MIDI, stems and join points of the Tandem Rails listening set."""

import json
import wave
from pathlib import Path

import mido
import numpy as np

ROOT = Path(__file__).parent
DATA = json.loads((ROOT / "music.json").read_text(encoding="utf-8"))
RATE = DATA["sampleRate"]
PPQ = DATA["ppq"]
JUNCTION = DATA["junction"]


def drops(track):
    return [s for s in track["sections"] if s["id"] in ("Drop", "Pounce")]


def pcm(path, frames, channels):
    with wave.open(str(ROOT / path)) as file:
        assert (file.getframerate(), file.getnchannels(), file.getsampwidth()) == (RATE, channels, 2), path
        assert file.getnframes() == frames, path
        return np.frombuffer(file.readframes(frames), dtype="<i2").reshape(frames, channels)


def check_score(name, track):
    midi = mido.MidiFile(ROOT / track["midi"])
    assert (midi.type, midi.ticks_per_beat) == (1, PPQ), name
    assert [tr.name for tr in midi.tracks[1:]] == [layer["id"] for layer in DATA["layers"]], name
    assert DATA["meter"] == [4, 4] and track["startOffsetFrames"] == 0, name
    end = track["bars"] * 4 * PPQ
    assert all(sum(msg.time for msg in tr) == end for tr in midi.tracks), name

    tick = elapsed = 0
    tempo = key = meter = None
    markers = []
    changes = []
    for msg in midi.tracks[0]:
        tick += msg.time
        if msg.time:
            elapsed += msg.time * tempo
        if msg.type == "time_signature":
            meter = [msg.numerator, msg.denominator]
        if msg.type == "set_tempo":
            tempo = msg.tempo
        if msg.type == "key_signature":
            assert key != msg.key, (name, tick)
            key = msg.key
            changes.append(tick)
        if msg.type in ("set_tempo", "key_signature", "marker"):
            assert tick % (4 * PPQ) == 0, (name, tick)
        if msg.type == "marker":
            assert meter == DATA["meter"], (name, msg)
            frame = round(elapsed * RATE / (PPQ * 1_000_000))
            markers.append((msg.text, tick // (4 * PPQ) + 1, frame, 60_000_000 / tempo, key))

    assert len(changes) >= 3 and changes[0] == 0, name
    assert markers == [(s["id"], s["bar"], s["frame"], s["bpm"], s["key"]) for s in track["sections"]], name
    assert round(midi.length * RATE) == track["frames"], name
    cuts = set(changes[1:])
    if name in JUNCTION["fromTracks"]:
        cuts.add((JUNCTION["insertBeforeBar"] - 1) * 4 * PPQ)
    accents = {(s["bar"] - 1) * 4 * PPQ for s in drops(track)}
    bass = set()
    for channel, tr in enumerate(midi.tracks[1:]):
        active = {}
        tick = 0
        for msg in tr:
            tick += msg.time
            if msg.is_meta:
                continue
            assert msg.channel == channel, (name, tr.name, msg)
            if msg.type == "note_on" and msg.velocity:
                assert msg.note not in active, (name, tr.name, tick)
                active[msg.note] = tick
                if tr.name == "core" and msg.note < 60:
                    bass.add(tick)
            elif msg.type in ("note_off", "note_on"):
                attack = active.pop(msg.note)
                assert attack < tick and not any(attack < cut < tick for cut in cuts), (name, attack, tick)
                # Keep the first half of the hold available for a last beat cue.
                assert not any(attack < hit and tick > hit - PPQ // 2 for hit in accents), (
                    name, tr.name, "release before the final eighth", attack, tick
                )
        assert not active, (name, tr.name)
    assert accents <= bass, (name, "missing core bass accent at ticks", accents - bass)


def check_audio(name, track):
    total = track["frames"]
    mix = pcm(track["mix"], total, 2)
    stems = [pcm(track["stems"][s["id"]], total, 1) for s in DATA["layers"]]
    assert all(np.any(audio) for audio in stems), name
    for offset in range(0, total, RATE):
        block = slice(offset, offset + RATE)
        combined = np.zeros_like(mix[block], dtype=float)
        for audio, layer in zip(stems, DATA["layers"], strict=True):
            combined += audio[block] * layer["gainLR"]
            assert np.max(np.abs(combined)) < 32767, (name, offset, layer["id"])
        assert np.max(np.abs(mix[block] - combined)) <= 1.001, (name, offset)
    edges = [0, total - 1]
    if name in JUNCTION["fromTracks"]:
        resume = next(s for s in track["sections"] if s["bar"] == JUNCTION["insertBeforeBar"])
        edges += [resume["frame"] - 1, resume["frame"]]
    for audio in stems:
        assert np.max(np.abs(audio[edges].astype(int))) < 64, (name, edges)
    for drop in drops(track):
        # Check the rendered decay and attack in each selectable arrangement.
        hit = drop["frame"]
        before, after = round(0.15 * RATE), round(0.10 * RATE)
        excerpt = np.zeros((before + after, 2))
        for audio, layer in zip(stems, DATA["layers"], strict=True):
            excerpt += audio[hit - before:hit + after] * layer["gainLR"]
            quiet = np.mean(excerpt[:before] ** 2)
            accent = np.mean(excerpt[before:] ** 2)
            assert accent > 16 * quiet, (name, drop["id"], layer["id"], "expected 4x RMS on the drop")
    print(f"{name}: {track['bars']} bars, {total} frames, MIDI and stems OK")


def main():
    harmony = json.loads((ROOT / "harmony.json").read_text(encoding="utf-8"))
    tracks = DATA["tracks"]
    vertical = DATA["vertical"]
    assert [row["id"] for row in DATA["layers"]] == ["core", "body", "spark"]
    initial = vertical["initialLayers"]
    assert type(initial) is int and 1 <= initial <= len(DATA["layers"])
    assert 0 <= vertical["lowerBelow"] < vertical["raiseAt"] <= 1
    window = vertical["intervalBars"]
    assert type(window) is int and window > 0
    assert JUNCTION["fallback"] == "continue" and set(JUNCTION["fromTracks"]) == {"g1", "g2", "common"}
    assert set(JUNCTION["scenes"]) == {"boss", "cupboard"}
    assert (JUNCTION["insertBeforeBar"] - 1) % window == 0
    for name, track in tracks.items():
        assert track["bars"] % window == 0, name
        for section in track["sections"]:
            assert 1 <= section["energy"] <= 4, (name, section["id"])
            assert 0 < vertical["fadeMs"] < 60_000 / section["bpm"], name
        assert len(harmony[name]) == track["bars"] and all(len(row) == 2 for row in harmony[name])
        check_score(name, track)
        check_audio(name, track)
    for name in JUNCTION["fromTracks"]:
        sections = tracks[name]["sections"]
        resume = next(i for i, s in enumerate(sections) if s["bar"] == JUNCTION["insertBeforeBar"])
        assert sections[resume - 1]["bar"] == JUNCTION["lockAtBar"] < sections[resume]["bar"]
        for target in JUNCTION["scenes"]:
            scene = tracks[target]["sections"]
            assert sections[resume - 1]["bpm"] == scene[0]["bpm"]
            assert scene[-1]["bpm"] == sections[resume]["bpm"]
            assert scene[0]["frame"] == 0
            print(f"{name} -> {target} -> {name}: compatible pulse")


if __name__ == "__main__":
    main()
