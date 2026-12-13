# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "obsws-python==1.8.1",
#   "python-dotenv>=1.0.1",
#   "pillow>=11",
# ]
# ///
"""Offline tests for capture_doctor.py; no OBS, bridge, or live Studio is required."""

from __future__ import annotations

import base64
import copy
import json
import struct
import tempfile
import zlib
from pathlib import Path
from typing import Any

import capture_doctor as doctor

REPO_ROOT = Path(__file__).resolve().parents[1]
EXPECTED_TITLE = doctor.expected_window_title(REPO_ROOT, "sandbox")


def png_chunk(kind: bytes, payload: bytes) -> bytes:
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)


def make_png(width: int, height: int, rgb: tuple[int, int, int]) -> bytes:
    row = b"\x00" + bytes(rgb) * width
    payload = zlib.compress(row * height)
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + png_chunk(b"IDAT", payload)
        + png_chunk(b"IEND", b"")
    )


def make_pattern_png(width: int, height: int, pixel: Any) -> bytes:
    rows = []
    for y in range(height):
        rows.append(b"\x00" + b"".join(bytes(pixel(x, y)) for x in range(width)))
    payload = zlib.compress(b"".join(rows))
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + png_chunk(b"IDAT", payload)
        + png_chunk(b"IEND", b"")
    )


def screenshot_data(rgb: tuple[int, int, int] = (80, 90, 100)) -> str:
    return "data:image/png;base64," + base64.b64encode(make_png(8, 8, rgb)).decode("ascii")


def screenshot_data_from_png(data: bytes) -> str:
    return "data:image/png;base64," + base64.b64encode(data).decode("ascii")


class FakeWin32:
    def __init__(self, root: doctor.WindowInfo, descendants: list[doctor.WindowInfo]):
        self.root = root
        self.child_windows = descendants

    def find_studio_windows(self) -> list[doctor.WindowInfo]:
        return [self.root]

    def descendants(self, root_hwnd: int) -> list[doctor.WindowInfo]:
        assert root_hwnd == self.root.hwnd
        return list(self.child_windows)


def window(
    hwnd: int,
    parent: int,
    rect: tuple[int, int, int, int],
    *,
    title: str = "RobloxStudio",
    class_name: str = "Qt5159QWindowIcon",
    visible: bool = True,
    iconic: bool = False,
) -> doctor.WindowInfo:
    return doctor.WindowInfo(
        hwnd=hwnd,
        title=title,
        class_name=class_name,
        rect=rect,
        client=rect,
        visible=visible,
        iconic=iconic,
        parent=parent,
    )


def studio_fixture() -> FakeWin32:
    root = window(
        1,
        0,
        (1912, -8, 3848, 1040),
        title=EXPECTED_TITLE,
    )
    root = doctor.WindowInfo(
        hwnd=root.hwnd,
        title=root.title,
        class_name=root.class_name,
        rect=root.rect,
        client=(1920, 0, 3840, 1032),
        visible=True,
        iconic=False,
        parent=0,
    )
    descendants = [
        window(2, 1, (1920, 127, 3840, 963)),
        window(3, 2, (2203, 127, 3288, 963)),
        window(4, 3, (2206, 156, 3285, 960)),
        window(5, 4, (2206, 156, 3285, 960)),  # nested duplicate container
        window(6, 5, (2206, 156, 3285, 960)),  # actual leaf viewport
        window(7, 6, (2206, 156, 2306, 186), visible=False),
        window(8, 2, (1920, 127, 2200, 543)),
        window(9, 2, (3291, 127, 3840, 420)),
        window(10, 1, (1920, 0, 3840, 32)),
        window(11, 1, (1920, 1000, 3840, 1032)),
    ]
    return FakeWin32(root, descendants)


class FakeObs:
    def __init__(
        self,
        *,
        enabled: bool = True,
        black: bool = False,
        transform: dict[str, Any] | None = None,
        screenshot: str | None = None,
    ):
        self.enabled = enabled
        self.black = black
        self.screenshot = screenshot
        self.requests: list[str] = []
        self.transform = transform or {
            "alignment": 5,
            "boundsAlignment": 0,
            "boundsHeight": 0.0,
            "boundsType": "OBS_BOUNDS_NONE",
            "boundsWidth": 0.0,
            "cropBottom": 0,
            "cropLeft": 0,
            "cropRight": 0,
            "cropTop": 0,
            "cropToBounds": False,
            "height": 1032.0,
            "positionX": 0.0,
            "positionY": 0.0,
            "rotation": 0.0,
            "scaleX": 1.0,
            "scaleY": 1.0,
            "sourceHeight": 1032.0,
            "sourceWidth": 1920.0,
            "width": 1920.0,
        }

    def __call__(self, request_type: str, payload: dict[str, Any] | None = None) -> dict[str, Any]:
        self.requests.append(request_type)
        if request_type == "GetVersion":
            return {"obsVersion": "33.0.3", "supportedImageFormats": ["png"]}
        if request_type == "GetSceneList":
            return {"currentProgramSceneName": "Default", "scenes": [{"sceneName": "Default"}]}
        if request_type == "GetVideoSettings":
            return {
                "baseWidth": 1920,
                "baseHeight": 1080,
                "outputWidth": 1920,
                "outputHeight": 1080,
                "fpsNumerator": 30,
                "fpsDenominator": 1,
            }
        if request_type == "GetProfileParameter":
            category = (payload or {}).get("parameterCategory")
            if category == "Output":
                return {"parameterValue": "Simple", "defaultParameterValue": "Simple"}
            return {"parameterValue": "hybrid_mp4", "defaultParameterValue": "hybrid_mp4"}
        if request_type == "GetSceneItemList":
            return {
                "sceneItems": [
                    {
                        "inputKind": "window_capture",
                        "sceneItemEnabled": self.enabled,
                        "sceneItemId": 1,
                        "sourceName": "Studio Capture",
                        "sourceType": "OBS_SOURCE_TYPE_INPUT",
                    }
                ]
            }
        if request_type == "GetSceneItemEnabled":
            return {"sceneItemEnabled": self.enabled}
        if request_type == "GetInputSettings":
            target = EXPECTED_TITLE.replace(":", "#3A") + ":Qt5159QWindowIcon:RobloxStudioBeta.exe"
            return {"inputKind": "window_capture", "inputSettings": {"window": target}}
        if request_type == "GetSourceActive":
            return {"videoActive": True, "videoShowing": True}
        if request_type == "GetSceneItemTransform":
            return {"sceneItemTransform": copy.deepcopy(self.transform)}
        if request_type == "GetSourceScreenshot":
            return {"imageData": self.screenshot or screenshot_data((0, 0, 0) if self.black else (80, 90, 100))}
        raise AssertionError(f"unexpected request {request_type}")


def test_happy_path_auto_crop() -> None:
    obs = FakeObs()
    result = doctor.check_target(obs, "sandbox", repo_root=REPO_ROOT, win32_backend=studio_fixture())
    assert result["ok"] is True, result
    assert all(request_type.startswith("Get") for request_type in obs.requests)
    assert result["crop"] == "1078:804:286:156"
    assert result["fps"] == 30.0
    assert result["format"] == "hybrid_mp4"
    assert any("60 fps" in warning for warning in result["warnings"])
    assert result["preview"]["checked"] is True and result["preview"]["black"] is False


def test_explicit_viewport_size_crop() -> None:
    result = doctor.check_target(
        FakeObs(),
        "sandbox",
        repo_root=REPO_ROOT,
        viewport_size=(1079, 804),
        win32_backend=studio_fixture(),
    )
    assert result["ok"] is True, result
    assert result["crop"] == "1078:804:286:156"
    assert result["viewport"]["method"] == "--viewport 1079x804"


def test_disabled_capture_is_hard_failure() -> None:
    result = doctor.check_target(FakeObs(enabled=False), "sandbox", repo_root=REPO_ROOT, win32_backend=studio_fixture())
    assert result["ok"] is False
    assert any("disabled" in error for error in result["errors"])


def test_minimized_studio_is_hard_failure() -> None:
    fixture = studio_fixture()
    fixture.root = doctor.WindowInfo(**{**fixture.root.__dict__, "iconic": True})
    result = doctor.check_target(FakeObs(), "sandbox", repo_root=REPO_ROOT, win32_backend=fixture)
    assert result["ok"] is False
    assert any("minimized" in error for error in result["errors"])


def test_ambiguous_auto_viewport_is_refused() -> None:
    fixture = studio_fixture()
    fixture.child_windows.append(window(20, 1, (2500, 156, 3579, 960)))
    result = doctor.check_target(FakeObs(), "sandbox", repo_root=REPO_ROOT, win32_backend=fixture)
    assert result["ok"] is False
    assert "crop" not in result
    assert any("ambiguous" in error for error in result["errors"])


def test_black_preview_is_hard_failure() -> None:
    result = doctor.check_target(FakeObs(black=True), "sandbox", repo_root=REPO_ROOT, win32_backend=studio_fixture())
    assert result["ok"] is False
    assert any("black" in error for error in result["errors"])
    assert result["preview"]["black"] is True


def test_black_viewport_surrounded_by_bright_editor_is_hard_failure() -> None:
    def pixel(x: int, y: int) -> tuple[int, int, int]:
        if 100 <= x < 450 and 60 <= y < 330:
            return (0, 0, 0)
        return (220, 220, 220)

    data = make_pattern_png(640, 360, pixel)
    whole = doctor.analyze_png(data)
    assert whole["blackRatio"] < 0.995
    result = doctor.check_target(
        FakeObs(screenshot=screenshot_data_from_png(data)),
        "sandbox",
        repo_root=REPO_ROOT,
        win32_backend=studio_fixture(),
    )
    assert result["ok"] is False
    assert result["preview"]["black"] is True
    assert result["preview"]["blackRatio"] == 1.0


def test_transform_scaling_and_output_scaling() -> None:
    transform = {
        "sourceWidth": 200,
        "sourceHeight": 100,
        "positionX": 10,
        "positionY": 20,
        "scaleX": 0.5,
        "scaleY": 0.5,
        "cropLeft": 0,
        "cropTop": 0,
        "cropRight": 0,
        "cropBottom": 0,
        "rotation": 0,
        "boundsType": "OBS_BOUNDS_NONE",
    }
    crop, _derivation, errors = doctor.compute_output_crop(
        {"x": 20.0, "y": 30.0, "width": 100.0, "height": 50.0},
        (200, 100),
        transform,
        (400, 200),
        (800, 400),
    )
    assert errors == []
    assert crop == {"x": 40, "y": 70, "width": 100, "height": 50}


def test_center_alignment_adjusts_obs_position_anchor() -> None:
    transform = {
        "sourceWidth": 200,
        "sourceHeight": 100,
        "positionX": 100,
        "positionY": 50,
        "scaleX": 1,
        "scaleY": 1,
        "cropLeft": 0,
        "cropTop": 0,
        "cropRight": 0,
        "cropBottom": 0,
        "rotation": 0,
        "alignment": 0,
        "boundsType": "OBS_BOUNDS_NONE",
    }
    crop, _derivation, errors = doctor.compute_output_crop(
        {"x": 20.0, "y": 30.0, "width": 100.0, "height": 50.0},
        (200, 100),
        transform,
        (200, 100),
        (200, 100),
    )
    assert errors == []
    assert crop == {"x": 20, "y": 30, "width": 100, "height": 50}


def test_crop_alignment_moves_inward_to_even_dimensions() -> None:
    transform = {
        "sourceWidth": 200,
        "sourceHeight": 200,
        "positionX": 0,
        "positionY": 0,
        "scaleX": 1,
        "scaleY": 1,
        "cropLeft": 0,
        "cropTop": 0,
        "cropRight": 0,
        "cropBottom": 0,
        "rotation": 0,
        "boundsType": "OBS_BOUNDS_NONE",
    }
    crop, _derivation, errors = doctor.compute_output_crop(
        {"x": 1.0, "y": 3.0, "width": 99.0, "height": 99.0},
        (200, 200),
        transform,
        (200, 200),
        (200, 200),
    )
    assert errors == []
    assert crop == {"x": 2, "y": 4, "width": 98, "height": 98}


def test_crop_outside_output_is_refused() -> None:
    transform = {
        "sourceWidth": 200,
        "sourceHeight": 100,
        "positionX": -10,
        "positionY": 0,
        "scaleX": 1,
        "scaleY": 1,
        "cropLeft": 0,
        "cropTop": 0,
        "cropRight": 0,
        "cropBottom": 0,
        "rotation": 0,
        "boundsType": "OBS_BOUNDS_NONE",
    }
    crop, _derivation, errors = doctor.compute_output_crop(
        {"x": 0.0, "y": 0.0, "width": 50.0, "height": 50.0},
        (200, 100),
        transform,
        (200, 100),
        (200, 100),
    )
    assert crop is None
    assert any("outside" in error for error in errors)


def test_png_analysis_detects_black() -> None:
    black = doctor.analyze_png(make_png(8, 8, (0, 0, 0)))
    bright = doctor.analyze_png(make_png(8, 8, (200, 200, 200)))
    assert black["blackRatio"] == 1.0
    assert bright["blackRatio"] == 0.0


class FakeHealthResponse:
    def __init__(self, payload: dict[str, Any], status: int = 200):
        self.payload = payload
        self.status = status

    def __enter__(self) -> "FakeHealthResponse":
        return self

    def __exit__(self, *_args: Any) -> None:
        return None

    def read(self) -> bytes:
        return json.dumps(self.payload).encode("utf-8")


def check_health_payload(payload: dict[str, Any]) -> dict[str, Any]:
    original_urlopen = doctor.urllib.request.urlopen

    def fake_urlopen(_url: str, timeout: float) -> FakeHealthResponse:
        assert timeout > 0
        return FakeHealthResponse(payload)

    doctor.urllib.request.urlopen = fake_urlopen
    try:
        return doctor.check_bridge_health(18765)
    finally:
        doctor.urllib.request.urlopen = original_urlopen


def test_bridge_health_rejects_disconnected_and_dry_run_false_positives() -> None:
    valid = {"ok": True, "connected": True, "dryRun": False}
    assert check_health_payload(valid)["ok"] is True
    assert check_health_payload({**valid, "connected": False})["ok"] is False
    assert check_health_payload({**valid, "dryRun": True})["ok"] is False


def test_project_http_enabled_check() -> None:
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        project_dir = root / "games" / "sandbox"
        project_dir.mkdir(parents=True)
        (project_dir / "default.project.json").write_text(
            json.dumps({"tree": {"HttpService": {"$properties": {"HttpEnabled": True}}}}),
            encoding="utf-8",
        )
        assert doctor.check_project_http_enabled(root, "sandbox")["ok"] is True
        (project_dir / "default.project.json").write_text(
            json.dumps({"tree": {"HttpService": {"$properties": {"HttpEnabled": False}}}}),
            encoding="utf-8",
        )
        assert doctor.check_project_http_enabled(root, "sandbox")["ok"] is False


def test_parse_viewport() -> None:
    assert doctor.parse_viewport("1079x804") == (1079, 804)
    try:
        doctor.parse_viewport("1079,804")
    except ValueError:
        pass
    else:
        raise AssertionError("invalid viewport accepted")


def run_tests() -> int:
    tests = [
        test_happy_path_auto_crop,
        test_explicit_viewport_size_crop,
        test_disabled_capture_is_hard_failure,
        test_minimized_studio_is_hard_failure,
        test_ambiguous_auto_viewport_is_refused,
        test_black_preview_is_hard_failure,
        test_black_viewport_surrounded_by_bright_editor_is_hard_failure,
        test_transform_scaling_and_output_scaling,
        test_center_alignment_adjusts_obs_position_anchor,
        test_crop_alignment_moves_inward_to_even_dimensions,
        test_crop_outside_output_is_refused,
        test_png_analysis_detects_black,
        test_bridge_health_rejects_disconnected_and_dry_run_false_positives,
        test_project_http_enabled_check,
        test_parse_viewport,
    ]
    failures: list[dict[str, str]] = []
    for test in tests:
        try:
            test()
        except Exception as exc:
            failures.append({"test": test.__name__, "error": f"{type(exc).__name__}: {exc}"})
    print(
        json.dumps(
            {"ok": not failures, "passed": len(tests) - len(failures), "failed": len(failures), "failures": failures},
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0 if not failures else 1


if __name__ == "__main__":
    raise SystemExit(run_tests())
