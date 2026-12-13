"""Verify and export local OBS capture media with ffmpeg/ffprobe."""

from __future__ import annotations

import argparse
import filecmp
import json
import math
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

MEDIA_SUFFIXES = {".mp4", ".mkv", ".mov", ".webm"}
CROP_RE = re.compile(r"^([1-9]\d*):([1-9]\d*):(\d+):(\d+)$")
NUMBER_RE = r"[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?"
BLACK_RE = re.compile(rf"black_start:\s*{NUMBER_RE}\s+black_end:\s*{NUMBER_RE}\s+black_duration:\s*({NUMBER_RE})")
FREEZE_START_RE = re.compile(rf"freezedetect\.freeze_start:\s*({NUMBER_RE})")
FREEZE_DURATION_RE = re.compile(rf"freezedetect\.freeze_duration:\s*({NUMBER_RE})")
FREEZE_END_RE = re.compile(rf"freezedetect\.freeze_end:\s*({NUMBER_RE})")


class MediaError(Exception):
    pass


_TOOL_CACHE: dict[str, str] = {}
_TOOL_VERSION_TIMEOUT = 2.0


def _mise_native_binary(path: Path) -> Path | None:
    if os.name != "nt" or path.suffix.lower() != ".cmd":
        return None
    if ".mise-bins" not in {part.lower() for part in path.parts}:
        return None
    candidate = path.parent.parent / "Library" / "bin" / f"{path.stem}.exe"
    return candidate if candidate.is_file() else None


def _tool_version_succeeds(path: Path) -> bool:
    try:
        completed = subprocess.run(
            [str(path), "-version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=_TOOL_VERSION_TIMEOUT,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    return completed.returncode == 0


def media_tool(name: str) -> str:
    cached = _TOOL_CACHE.get(name)
    if cached is not None:
        return cached
    resolved = shutil.which(name)
    if resolved is None:
        raise MediaError(f"{name}_unavailable")

    candidates: list[Path] = []
    paths = [Path(resolved)]
    if os.name == "nt":
        for entry in os.environ.get("PATH", "").split(os.pathsep):
            if entry:
                paths.append(Path(entry) / f"{name}.cmd")
    for path in paths:
        native = _mise_native_binary(path)
        if native is not None:
            candidates.append(native)
    candidates.append(Path(resolved))

    for candidate in dict.fromkeys(candidates):
        absolute = candidate.resolve()
        if _tool_version_succeeds(absolute):
            result = str(absolute)
            _TOOL_CACHE[name] = result
            return result
    raise MediaError(f"{name}_unavailable")


def _run(args: list[str]) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(args, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=None)
    except OSError as exc:
        raise MediaError(f"process_start_failed:{args[0]}") from exc


def _finite_float(value: Any) -> float | None:
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    return number if math.isfinite(number) else None


def _frame_rate(value: Any) -> float | None:
    if not isinstance(value, str):
        return None
    if "/" in value:
        numerator, denominator = value.split("/", 1)
        try:
            den = float(denominator)
            if den == 0:
                return None
            number = float(numerator) / den
        except ValueError:
            return None
    else:
        try:
            number = float(value)
        except ValueError:
            return None
    return number if math.isfinite(number) else None


def probe(path: Path) -> dict[str, Any]:
    path = Path(path)
    if not path.is_file():
        raise MediaError("input_missing")
    args = [
        media_tool("ffprobe"),
        "-v",
        "error",
        "-select_streams",
        "v:0",
        "-count_frames",
        "-show_entries",
        "stream=width,height,avg_frame_rate,nb_read_frames,duration:format=duration",
        "-of",
        "json",
        str(path),
    ]
    completed = _run(args)
    if completed.returncode != 0:
        raise MediaError("ffprobe_failed")
    try:
        data = json.loads(completed.stdout)
        stream = data.get("streams", [])[0]
    except (json.JSONDecodeError, IndexError, TypeError) as exc:
        raise MediaError("ffprobe_output_invalid") from exc

    duration = _finite_float(stream.get("duration"))
    if duration is None:
        duration = _finite_float(data.get("format", {}).get("duration"))
    if duration is None:
        raise MediaError("video_duration_missing")
    try:
        width = int(stream.get("width"))
        height = int(stream.get("height"))
        frames = int(stream.get("nb_read_frames"))
    except (TypeError, ValueError) as exc:
        raise MediaError("video_metadata_missing") from exc
    fps = _frame_rate(stream.get("avg_frame_rate"))
    if fps is None:
        raise MediaError("video_fps_missing")
    return {"width": width, "height": height, "fps": fps, "frames": frames, "duration": duration}


def _decode_scan(path: Path, duration: float) -> tuple[list[str], list[str]]:
    args = [
        media_tool("ffmpeg"),
        "-nostdin",
        "-hide_banner",
        "-v",
        "info",
        "-xerror",
        "-i",
        str(path),
        "-an",
        "-vf",
        "blackdetect=d=0.5:pic_th=0.98:pix_th=0.10,freezedetect=n=-50dB:d=1.0",
        "-f",
        "null",
        "-",
    ]
    completed = _run(args)
    errors: list[str] = []
    warnings: list[str] = []
    if completed.returncode != 0:
        errors.append("decode_failed")

    for match in BLACK_RE.finditer(completed.stderr):
        black_duration = float(match.group(1))
        if black_duration >= 0.5:
            errors.append(f"black_segment:{black_duration:.3f}")

    freeze_durations: list[float] = []
    open_start: float | None = None
    for line in completed.stderr.splitlines():
        start_match = FREEZE_START_RE.search(line)
        if start_match:
            open_start = float(start_match.group(1))
            continue
        duration_match = FREEZE_DURATION_RE.search(line)
        if duration_match and open_start is not None:
            freeze_durations.append(max(0.0, float(duration_match.group(1))))
            open_start = None
            continue
        end_match = FREEZE_END_RE.search(line)
        if end_match and open_start is not None:
            freeze_durations.append(max(0.0, float(end_match.group(1)) - open_start))
            open_start = None
    if open_start is not None:
        freeze_durations.append(max(0.0, duration - open_start))

    severe_freeze = max(1.0, duration * 0.8)
    for freeze_duration in freeze_durations:
        label = f"freeze_segment:{freeze_duration:.3f}"
        if freeze_duration >= severe_freeze:
            errors.append(label)
        elif freeze_duration > 0:
            warnings.append(label)
    return errors, warnings


def _empty_result() -> dict[str, Any]:
    return {
        "ok": False,
        "errors": [],
        "warnings": [],
        "width": 0,
        "height": 0,
        "fps": 0.0,
        "frames": 0,
        "duration": 0.0,
    }


def verify(
    path: Path,
    min_duration: float | None = None,
    min_fps: float | None = None,
    min_width: int | None = None,
    min_height: int | None = None,
) -> dict[str, Any]:
    result = _empty_result()
    try:
        measured = probe(Path(path))
    except MediaError as exc:
        result["errors"].append(str(exc))
        return result
    result.update(measured)
    errors: list[str] = result["errors"]

    duration = measured["duration"]
    fps = measured["fps"]
    if not math.isfinite(duration) or duration <= 0:
        errors.append("duration_invalid")
    if not math.isfinite(fps) or fps <= 0:
        errors.append("fps_invalid")
    if measured["frames"] <= 0:
        errors.append("frames_missing")
    if measured["width"] <= 0 or measured["height"] <= 0:
        errors.append("dimensions_invalid")

    if min_duration is not None and duration + (1.0 / fps if fps > 0 else 0.0) < min_duration:
        errors.append(f"duration_below_minimum:{min_duration:.3f}")
    if min_fps is not None and fps + 0.1 < min_fps:
        errors.append(f"fps_below_minimum:{min_fps:.3f}")
    if min_width is not None and measured["width"] < min_width:
        errors.append(f"width_below_minimum:{min_width}")
    if min_height is not None and measured["height"] < min_height:
        errors.append(f"height_below_minimum:{min_height}")

    if duration > 0 and math.isfinite(duration):
        decode_errors, decode_warnings = _decode_scan(Path(path), duration)
        errors.extend(decode_errors)
        result["warnings"].extend(decode_warnings)
    result["ok"] = not errors
    return result


def _read_metadata(shot_dir: Path) -> dict[str, Any]:
    metadata_path = shot_dir / "metadata.json"
    if not metadata_path.is_file():
        return {}
    try:
        value = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise MediaError("metadata_invalid") from exc
    if not isinstance(value, dict):
        raise MediaError("metadata_invalid")
    return value


def _resolve_input(input_path: Path) -> tuple[Path, Path, dict[str, Any], bool]:
    input_path = Path(input_path)
    if input_path.is_dir():
        originals = [item for item in input_path.iterdir() if item.is_file() and item.stem == "original"]
        if len(originals) != 1 or originals[0].suffix.lower() not in MEDIA_SUFFIXES:
            raise MediaError("shot_original_not_unique")
        return originals[0], input_path, _read_metadata(input_path), True
    if not input_path.is_file():
        raise MediaError("input_missing")
    if input_path.stem == "original":
        return input_path, input_path.parent, _read_metadata(input_path.parent), True
    return input_path, input_path.parent, {}, False


def _copy_legacy_source(source: Path) -> tuple[Path, Path]:
    shot_dir = source.parent / f"{source.stem}_export"
    shot_dir.mkdir(exist_ok=True)
    copied = shot_dir / f"original{source.suffix.lower()}"
    if copied.exists():
        if not copied.is_file() or not filecmp.cmp(source, copied, shallow=False):
            raise MediaError("original_copy_conflict")
    else:
        created = False
        try:
            with source.open("rb") as src, copied.open("xb") as dst:
                created = True
                shutil.copyfileobj(src, dst)
        except OSError as exc:
            if created:
                try:
                    copied.unlink(missing_ok=True)
                except OSError:
                    pass
            raise MediaError("original_copy_failed") from exc
    return copied, shot_dir


def _parse_crop(value: Any) -> tuple[int, int, int, int] | None:
    if value is None:
        return None
    if not isinstance(value, str):
        raise MediaError("crop_invalid")
    match = CROP_RE.fullmatch(value.strip())
    if match is None:
        raise MediaError("crop_invalid")
    return tuple(int(part) for part in match.groups())  # type: ignore[return-value]


def _validate_crop(crop: tuple[int, int, int, int], width: int, height: int) -> None:
    crop_w, crop_h, crop_x, crop_y = crop
    if crop_x + crop_w > width or crop_y + crop_h > height:
        raise MediaError("crop_out_of_bounds")


def _unique_path(directory: Path, stem: str, suffix: str) -> Path:
    for attempt in range(1000):
        name = f"{stem}{suffix}" if attempt == 0 else f"{stem}_{attempt + 1}{suffix}"
        candidate = directory / name
        if not candidate.exists():
            return candidate
    raise MediaError("output_name_unavailable")


def _default_min_duration(metadata: dict[str, Any], requested: float | None) -> float | None:
    if requested is not None:
        return requested
    observed = _finite_float(metadata.get("obsDuration"))
    if observed is None:
        return None
    return max(0.0, observed - 0.15)


def _write_metadata_atomic(shot_dir: Path, metadata: dict[str, Any]) -> None:
    target = shot_dir / "metadata.json"
    fd, temporary_name = tempfile.mkstemp(prefix=".metadata-", suffix=".json", dir=shot_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as file:
            json.dump(metadata, file, ensure_ascii=False, indent=2)
            file.write("\n")
        os.replace(temporary_name, target)
    except Exception:
        try:
            os.unlink(temporary_name)
        except OSError:
            pass
        raise


def _display_path(path: Path) -> str:
    try:
        return path.resolve().relative_to(Path.cwd().resolve()).as_posix()
    except ValueError:
        return str(path)


def export(
    input_path: Path,
    mode: str | None = None,
    crop: str | None = None,
    min_duration: float | None = None,
) -> dict[str, Any]:
    try:
        source, input_shot, metadata, already_shot = _resolve_input(Path(input_path))
        if not already_shot:
            source, shot_dir = _copy_legacy_source(source)
            metadata = _read_metadata(shot_dir)
        else:
            shot_dir = input_shot

        selected_mode = mode or metadata.get("mode") or "cinematic"
        if selected_mode not in {"debug", "cinematic"}:
            raise MediaError("mode_invalid")
        crop_value = crop if crop is not None else metadata.get("crop")
        parsed_crop = None
        if selected_mode == "cinematic":
            parsed_crop = _parse_crop(crop_value)
            if parsed_crop is None:
                raise MediaError("crop_required")
        elif crop is not None:
            raise MediaError("crop_not_allowed_for_debug")

        effective_min_duration = _default_min_duration(metadata, min_duration)
        source_check = probe(source)
        source_duration = float(source_check["duration"])
        source_fps = float(source_check["fps"])
        if (
            not math.isfinite(source_duration)
            or source_duration <= 0
            or not math.isfinite(source_fps)
            or source_fps <= 0
            or int(source_check["frames"]) <= 0
            or int(source_check["width"]) <= 0
            or int(source_check["height"]) <= 0
        ):
            raise MediaError("source_video_invalid")
        if effective_min_duration is not None and source_duration + 1.0 / source_fps < effective_min_duration:
            raise MediaError(f"source_duration_below_minimum:{effective_min_duration:.3f}")

        source_width = int(source_check["width"])
        source_height = int(source_check["height"])
        if parsed_crop is not None:
            _validate_crop(parsed_crop, source_width, source_height)
        crop_text = ":".join(str(part) for part in parsed_crop) if parsed_crop is not None else None

        output = _unique_path(shot_dir, selected_mode, ".mp4")
        command = [
            media_tool("ffmpeg"),
            "-nostdin",
            "-n",
            "-xerror",
            "-i",
            str(source),
            "-map",
            "0:v:0",
            "-map",
            "0:a?",
        ]
        if parsed_crop is not None:
            crop_w, crop_h, crop_x, crop_y = parsed_crop
            command += ["-vf", f"crop={crop_w}:{crop_h}:{crop_x}:{crop_y}"]
        command += [
            "-c:v",
            "libx264",
            "-crf",
            "16",
            "-preset",
            "fast",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
            "-movflags",
            "+faststart",
            str(output),
        ]
        completed = _run(command)
        if completed.returncode != 0:
            result = _empty_result()
            result["errors"].append("export_encode_failed")
            return result

        exported_check = verify(output, min_duration=effective_min_duration)
        source_fps = float(source_check["fps"])
        tolerance = 1.0 / source_fps if source_fps > 0 else 0.0
        duration_delta = abs(float(exported_check["duration"]) - float(source_check["duration"]))
        if duration_delta > tolerance:
            exported_check["errors"].append(f"export_duration_mismatch:{duration_delta:.3f}")
        exported_check["ok"] = not exported_check["errors"]
        if not exported_check["ok"]:
            return exported_check

        preview = _unique_path(shot_dir, "preview", ".jpg")
        tile_rate = f"fps=6/{float(exported_check['duration']):.6f},scale=480:-2,tile=2x3"
        preview_command = [
            media_tool("ffmpeg"),
            "-nostdin",
            "-n",
            "-xerror",
            "-i",
            str(output),
            "-vf",
            tile_rate,
            "-frames:v",
            "1",
            str(preview),
        ]
        preview_completed = _run(preview_command)
        if preview_completed.returncode != 0 or not preview.is_file() or preview.stat().st_size == 0:
            result = _empty_result()
            result["errors"].append("preview_encode_failed")
            return result

        updated_metadata = dict(metadata)
        updated_metadata.update(
            {
                "verification": exported_check,
                "exportPath": output.name,
                "previewPath": preview.name,
                "exportMode": selected_mode,
                "exportCrop": crop_text if selected_mode == "cinematic" else None,
            }
        )
        updated_metadata.setdefault("mode", selected_mode)
        if selected_mode == "cinematic":
            updated_metadata.setdefault("crop", crop_text)
        _write_metadata_atomic(shot_dir, updated_metadata)

        exported_check.update(
            {
                "exportPath": _display_path(output),
                "previewPath": _display_path(preview),
                "shotPath": _display_path(shot_dir),
                "mode": selected_mode,
                "crop": crop_text if selected_mode == "cinematic" else None,
            }
        )
        return exported_check
    except (MediaError, OSError) as exc:
        result = _empty_result()
        result["errors"].append(str(exc) if isinstance(exc, MediaError) else "export_failed")
        return result


def _json_line(payload: dict[str, Any]) -> None:
    print(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))


def _nonnegative_float(value: str) -> float:
    number = float(value)
    if not math.isfinite(number) or number < 0:
        raise argparse.ArgumentTypeError("must be a finite non-negative number")
    return number


def _positive_int(value: str) -> int:
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("must be positive")
    return number


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Verify and export OBS capture media")
    subparsers = parser.add_subparsers(dest="command", required=True)

    verify_parser = subparsers.add_parser("verify")
    verify_parser.add_argument("input", type=Path)
    verify_parser.add_argument("--min-duration", type=_nonnegative_float)
    verify_parser.add_argument("--min-fps", type=_nonnegative_float)
    verify_parser.add_argument("--min-width", type=_positive_int)
    verify_parser.add_argument("--min-height", type=_positive_int)

    export_parser = subparsers.add_parser("export")
    export_parser.add_argument("input", type=Path)
    export_parser.add_argument("--mode", choices=("debug", "cinematic"))
    export_parser.add_argument("--crop")
    export_parser.add_argument("--min-duration", type=_nonnegative_float)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        source, _, metadata, _ = _resolve_input(args.input)
        duration_minimum = _default_min_duration(metadata, args.min_duration)
        if args.command == "verify":
            result = verify(
                source,
                min_duration=duration_minimum,
                min_fps=args.min_fps,
                min_width=args.min_width,
                min_height=args.min_height,
            )
        else:
            result = export(args.input, mode=args.mode, crop=args.crop, min_duration=args.min_duration)
    except MediaError as exc:
        result = _empty_result()
        result["errors"].append(str(exc))
    except Exception:
        result = _empty_result()
        result["errors"].append("internal_error")
    _json_line(result)
    return 0 if result.get("ok") is True else 1


if __name__ == "__main__":
    raise SystemExit(main())
