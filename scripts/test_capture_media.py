"""Offline tests for scripts/capture_media.py using ffmpeg-generated media."""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from capture_media import media_tool

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "scripts" / "capture_media.py"
FFMPEG = media_tool("ffmpeg")


def run_ffmpeg(args: list[str]) -> None:
    completed = subprocess.run([FFMPEG, *args], capture_output=True, text=True, encoding="utf-8", errors="replace")
    if completed.returncode != 0:
        raise AssertionError(f"ffmpeg fixture generation failed:\n{completed.stderr[-2000:]}")


def make_testsrc(path: Path, duration: float = 3.0) -> None:
    run_ffmpeg(
        [
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            f"testsrc2=size=640x360:rate=30:duration={duration}",
            "-f",
            "lavfi",
            "-i",
            f"sine=frequency=440:duration={duration}",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
            "-shortest",
            str(path),
        ]
    )


def make_black(path: Path) -> None:
    run_ffmpeg(
        [
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "color=black:size=640x360:rate=30:duration=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
            "-shortest",
            str(path),
        ]
    )


def make_frozen(path: Path) -> None:
    run_ffmpeg(
        [
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "color=red:size=640x360:rate=30:duration=2.2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2.2",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
            "-shortest",
            str(path),
        ]
    )


def make_short_freeze(path: Path) -> None:
    run_ffmpeg(
        [
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=size=640x360:rate=30:duration=1.0",
            "-f",
            "lavfi",
            "-i",
            "color=red:size=640x360:rate=30:duration=1.2",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=size=640x360:rate=30:duration=1.3",
            "-filter_complex",
            "[0:v][1:v][2:v]concat=n=3:v=1[v]",
            "-map",
            "[v]",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            str(path),
        ]
    )


def cli(*args: object) -> tuple[subprocess.CompletedProcess[str], dict]:
    completed = subprocess.run(
        [sys.executable, str(CLI), *(str(arg) for arg in args)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    first_line = completed.stdout.strip().splitlines()[0] if completed.stdout.strip() else ""
    try:
        payload = json.loads(first_line)
    except json.JSONDecodeError as exc:
        raise AssertionError(f"CLI did not emit machine JSON: stdout={completed.stdout!r} stderr={completed.stderr!r}") from exc
    return completed, payload


def check(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="capture-media-test-") as temp_name:
        temp = Path(temp_name)
        valid = temp / "valid.mp4"
        black = temp / "black.mp4"
        frozen = temp / "frozen.mp4"
        short_freeze = temp / "short-freeze.mp4"
        make_testsrc(valid)
        make_black(black)
        make_frozen(frozen)
        make_short_freeze(short_freeze)

        process, result = cli("verify", valid)
        check(process.returncode == 0 and result["ok"] is True, f"valid verify failed: {result}")
        check(result["width"] == 640 and result["height"] == 360 and result["frames"] > 80, "valid measurement mismatch")
        print("PASS valid verify")

        process, result = cli("verify", valid, "--min-duration", "4")
        check(process.returncode != 0 and result["ok"] is False, "duration minimum did not fail")
        check(any(error.startswith("duration_below_minimum") for error in result["errors"]), "duration error missing")
        print("PASS minimum duration rejection")

        process, result = cli("verify", black)
        check(process.returncode != 0 and any(error.startswith("black_segment") for error in result["errors"]), "black video accepted")
        print("PASS black rejection")

        process, result = cli("verify", frozen)
        check(process.returncode != 0 and any(error.startswith("freeze_segment") for error in result["errors"]), "frozen video accepted")
        print("PASS frozen rejection")

        process, result = cli("verify", short_freeze)
        check(process.returncode == 0 and result["ok"] is True, f"short freeze became fatal: {result}")
        check(any(warning.startswith("freeze_segment") for warning in result["warnings"]), "short freeze warning missing")
        print("PASS short freeze warning")

        truncated = temp / "truncated.mp4"
        truncated.write_bytes(valid.read_bytes()[: valid.stat().st_size // 3])
        process, result = cli("verify", truncated)
        check(process.returncode != 0 and result["ok"] is False, "truncated video accepted")
        print("PASS truncated rejection")

        shot = temp / "shot"
        shot.mkdir()
        shutil.copy2(valid, shot / "original.mp4")
        metadata = {
            "mode": "cinematic",
            "game": "sandbox",
            "sceneId": "pv_cut01",
            "commit": "test-commit",
            "obsDuration": 3.0,
            "duration": 3.0,
            "crop": "320:180:0:0",
            "customKey": "preserved",
        }
        (shot / "metadata.json").write_text(json.dumps(metadata), encoding="utf-8")
        process, result = cli("export", shot)
        check(process.returncode == 0 and result["ok"] is True, f"cinematic export failed: {result}")
        exported = shot / "cinematic.mp4"
        preview = shot / "preview.jpg"
        check(exported.is_file() and exported.stat().st_size > 0, "cinematic export missing")
        check(preview.is_file() and preview.stat().st_size > 0, "preview.jpg missing")
        updated = json.loads((shot / "metadata.json").read_text(encoding="utf-8"))
        check(updated["customKey"] == "preserved" and updated["commit"] == "test-commit", "metadata keys not preserved")
        check(updated["exportPath"] == "cinematic.mp4" and updated["previewPath"] == "preview.jpg", "metadata output paths wrong")
        check(updated["mode"] == "cinematic" and updated["crop"] == "320:180:0:0", "metadata mode/crop wrong")
        check(updated["verification"]["ok"] is True and updated["verification"]["width"] == 320, "exported verification wrong")
        check((shot / "original.mp4").read_bytes() == valid.read_bytes(), "shot original changed")
        first_export_bytes = exported.read_bytes()
        first_preview_bytes = preview.read_bytes()
        print("PASS cinematic export metadata preview")

        process, result = cli("export", shot)
        check(process.returncode == 0 and result["ok"] is True, f"second export failed: {result}")
        check(exported.read_bytes() == first_export_bytes, "existing exported media was overwritten")
        check(preview.read_bytes() == first_preview_bytes, "existing preview media was overwritten")
        check((shot / "cinematic_2.mp4").is_file() and (shot / "preview_2.jpg").is_file(), "unique second outputs missing")
        updated = json.loads((shot / "metadata.json").read_text(encoding="utf-8"))
        check(updated["exportPath"] == "cinematic_2.mp4" and updated["previewPath"] == "preview_2.jpg", "second metadata paths wrong")
        check(updated["exportMode"] == "cinematic" and updated["exportCrop"] == "320:180:0:0", "cinematic export settings missing")
        print("PASS export avoids media overwrite")

        process, result = cli("export", shot, "--mode", "debug")
        check(process.returncode == 0 and result["ok"] is True, f"debug override export failed: {result}")
        check(result["mode"] == "debug" and result["crop"] is None, "debug override CLI mode/crop wrong")
        updated = json.loads((shot / "metadata.json").read_text(encoding="utf-8"))
        check(updated["mode"] == "cinematic" and updated["crop"] == "320:180:0:0", "debug override overwrote capture mode/crop")
        check(updated["exportMode"] == "debug" and updated["exportCrop"] is None, "debug export settings wrong")

        process, result = cli("export", shot)
        check(process.returncode == 0 and result["ok"] is True, f"default export after debug failed: {result}")
        check(result["mode"] == "cinematic" and result["crop"] == "320:180:0:0", "default export did not reuse original cinematic crop")
        updated = json.loads((shot / "metadata.json").read_text(encoding="utf-8"))
        check(updated["mode"] == "cinematic" and updated["crop"] == "320:180:0:0", "default export changed original capture mode/crop")
        check(updated["exportMode"] == "cinematic" and updated["exportCrop"] == "320:180:0:0", "default export settings wrong")
        print("PASS debug override preserves original capture settings")

        legacy = temp / "legacy.mp4"
        shutil.copy2(valid, legacy)
        process, result = cli("export", legacy, "--mode", "debug")
        legacy_shot = temp / "legacy_export"
        check(process.returncode == 0 and result["ok"] is True, f"debug legacy export failed: {result}")
        check((legacy_shot / "original.mp4").read_bytes() == valid.read_bytes(), "legacy original copy mismatch")
        check((legacy_shot / "debug.mp4").is_file(), "debug export missing")
        check(legacy.read_bytes() == valid.read_bytes(), "legacy input changed")
        print("PASS legacy debug export copy")

        bad_shot = temp / "bad-shot"
        bad_shot.mkdir()
        shutil.copy2(valid, bad_shot / "original.mp4")
        process, result = cli("export", bad_shot, "--mode", "cinematic", "--crop", "9999:100:0:0")
        check(process.returncode != 0 and any("crop" in error for error in result["errors"]), "bad crop accepted")
        print("PASS bad crop rejection")

        process, result = cli("export", bad_shot, "--mode", "cinematic")
        check(process.returncode != 0 and "crop_required" in result["errors"], "missing cinematic crop accepted")
        print("PASS missing crop rejection")

    print(json.dumps({"ok": True, "tests": 11}, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
