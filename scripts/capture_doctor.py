# /// script
# requires-python = ">=3.10"
# dependencies = [
#   "obsws-python==1.8.1",
#   "python-dotenv>=1.0.1",
#   "pillow>=11",
# ]
# ///
"""Read-only OBS/Roblox Studio capture preflight and viewport crop locator."""

from __future__ import annotations

import argparse
import base64
import ctypes
import io
import json
import math
import os
import re
import subprocess
import urllib.error
import urllib.request
from collections.abc import Callable
from ctypes import wintypes
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from PIL import Image

from capture_media import MediaError, media_tool

GAME_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
VIEWPORT_RE = re.compile(r"^(\d+)\s*[xX]\s*(\d+)$")
OBS_ESCAPE_RE = re.compile(r"#([0-9A-Fa-f]{2})")
DEFAULT_BRIDGE_PORT = 18765

RequestFn = Callable[[str, dict[str, Any] | None], dict[str, Any]]


@dataclass(frozen=True)
class WindowInfo:
    hwnd: int
    title: str
    class_name: str
    rect: tuple[int, int, int, int]
    client: tuple[int, int, int, int]
    visible: bool
    iconic: bool
    parent: int = 0

    @property
    def width(self) -> int:
        return max(0, self.rect[2] - self.rect[0])

    @property
    def height(self) -> int:
        return max(0, self.rect[3] - self.rect[1])

    @property
    def client_width(self) -> int:
        return max(0, self.client[2] - self.client[0])

    @property
    def client_height(self) -> int:
        return max(0, self.client[3] - self.client[1])

    @property
    def area(self) -> int:
        return self.width * self.height


class Win32Backend:
    """Small read-only Win32 window enumerator."""

    def __init__(self) -> None:
        if os.name != "nt" or not hasattr(ctypes, "windll"):
            raise RuntimeError("Win32 window inspection is only available on Windows")
        self.user32 = ctypes.windll.user32
        self.enum_proc_type = ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)
        self.user32.EnumWindows.argtypes = [self.enum_proc_type, wintypes.LPARAM]
        self.user32.EnumWindows.restype = wintypes.BOOL
        self.user32.EnumChildWindows.argtypes = [wintypes.HWND, self.enum_proc_type, wintypes.LPARAM]
        self.user32.EnumChildWindows.restype = wintypes.BOOL
        self.user32.GetParent.argtypes = [wintypes.HWND]
        self.user32.GetParent.restype = wintypes.HWND
        self.user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        self.user32.GetWindowTextW.restype = ctypes.c_int
        self.user32.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        self.user32.GetClassNameW.restype = ctypes.c_int
        self.user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        self.user32.GetWindowRect.restype = wintypes.BOOL
        self.user32.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        self.user32.GetClientRect.restype = wintypes.BOOL
        self.user32.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.POINT)]
        self.user32.ClientToScreen.restype = wintypes.BOOL
        self.user32.IsWindowVisible.argtypes = [wintypes.HWND]
        self.user32.IsWindowVisible.restype = wintypes.BOOL
        self.user32.IsIconic.argtypes = [wintypes.HWND]
        self.user32.IsIconic.restype = wintypes.BOOL
        try:
            # PER_MONITOR_AWARE_V2 is (HANDLE)-4; fall back for older Windows/Python combinations.
            self.user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
        except Exception:
            try:
                self.user32.SetProcessDPIAware()
            except Exception:
                pass

    def find_studio_windows(self) -> list[WindowInfo]:
        windows: list[WindowInfo] = []
        enum_proc = self.enum_proc_type

        def callback(hwnd: int, _lparam: int) -> bool:
            title = self._window_text(hwnd)
            if ".rbxl" in title.casefold() and "roblox studio" in title.casefold():
                windows.append(self._info(hwnd, 0))
            return True

        self.user32.EnumWindows(enum_proc(callback), 0)
        return windows

    def descendants(self, root_hwnd: int) -> list[WindowInfo]:
        # EnumChildWindows already walks the whole descendant tree. Recursing here
        # would enumerate nested levels repeatedly (and can explode into 100k+ rows).
        handles: list[int] = []
        enum_proc = self.enum_proc_type

        def callback(hwnd: int, _lparam: int) -> bool:
            handles.append(int(hwnd))
            return True

        self.user32.EnumChildWindows(root_hwnd, enum_proc(callback), 0)
        return [self._info(hwnd, int(self.user32.GetParent(hwnd) or 0)) for hwnd in handles]

    def _info(self, hwnd: int, parent: int) -> WindowInfo:
        return WindowInfo(
            hwnd=int(hwnd),
            title=self._window_text(hwnd),
            class_name=self._class_name(hwnd),
            rect=self._window_rect(hwnd),
            client=self._client_rect_screen(hwnd),
            visible=bool(self.user32.IsWindowVisible(hwnd)),
            iconic=bool(self.user32.IsIconic(hwnd)),
            parent=int(parent),
        )

    def _window_text(self, hwnd: int) -> str:
        buf = ctypes.create_unicode_buffer(1024)
        self.user32.GetWindowTextW(hwnd, buf, len(buf))
        return buf.value

    def _class_name(self, hwnd: int) -> str:
        buf = ctypes.create_unicode_buffer(256)
        self.user32.GetClassNameW(hwnd, buf, len(buf))
        return buf.value

    def _window_rect(self, hwnd: int) -> tuple[int, int, int, int]:
        rect = wintypes.RECT()
        self.user32.GetWindowRect(hwnd, ctypes.byref(rect))
        return int(rect.left), int(rect.top), int(rect.right), int(rect.bottom)

    def _client_rect_screen(self, hwnd: int) -> tuple[int, int, int, int]:
        rect = wintypes.RECT()
        self.user32.GetClientRect(hwnd, ctypes.byref(rect))
        left_top = wintypes.POINT(rect.left, rect.top)
        right_bottom = wintypes.POINT(rect.right, rect.bottom)
        self.user32.ClientToScreen(hwnd, ctypes.byref(left_top))
        self.user32.ClientToScreen(hwnd, ctypes.byref(right_bottom))
        return int(left_top.x), int(left_top.y), int(right_bottom.x), int(right_bottom.y)


def parse_viewport(value: str) -> tuple[int, int]:
    match = VIEWPORT_RE.fullmatch(value.strip())
    if not match:
        raise ValueError("viewport must use WxH, for example 1079x804")
    width, height = int(match.group(1)), int(match.group(2))
    if width < 8 or height < 8:
        raise ValueError("viewport dimensions must be at least 8 pixels")
    return width, height


def obs_unescape(value: str) -> str:
    return OBS_ESCAPE_RE.sub(lambda match: chr(int(match.group(1), 16)), value)


def normalize_window_title(value: str) -> str:
    return value.replace("/", "\\").casefold().strip()


def parse_window_capture_setting(raw: Any) -> dict[str, str] | None:
    if not isinstance(raw, str) or not raw:
        return None
    try:
        title, class_name, executable = raw.rsplit(":", 2)
    except ValueError:
        return None
    return {
        "title": obs_unescape(title),
        "className": obs_unescape(class_name),
        "executable": obs_unescape(executable),
    }


def expected_window_title(repo_root: Path, game: str) -> str:
    return f"{repo_root / 'build' / f'{game}.rbxl'} - Roblox Studio"


def number(value: Any, default: float = 0.0) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return default


def obs_call(
    request: RequestFn,
    request_type: str,
    payload: dict[str, Any] | None,
    errors: list[str],
    *,
    required: bool = True,
) -> dict[str, Any] | None:
    try:
        response = request(request_type, payload)
        return response if isinstance(response, dict) else {}
    except Exception as exc:
        if required:
            errors.append(f"OBS {request_type} failed ({type(exc).__name__})")
        return None


def select_studio_window(
    backend: Any, expected_title: str, errors: list[str]
) -> WindowInfo | None:
    try:
        windows = backend.find_studio_windows()
    except Exception as exc:
        errors.append(f"Win32 window enumeration failed ({type(exc).__name__})")
        return None
    expected = normalize_window_title(expected_title)
    matches = [window for window in windows if normalize_window_title(window.title) == expected]
    if not matches:
        errors.append(f"Roblox Studio window for {expected_title} is missing")
        return None
    if len(matches) > 1:
        errors.append(f"multiple Roblox Studio windows match {expected_title}")
        return None
    window = matches[0]
    if not window.visible:
        errors.append("Roblox Studio window is hidden")
        return None
    if window.iconic:
        errors.append("Roblox Studio window is minimized")
        return None
    if window.client_width < 8 or window.client_height < 8:
        errors.append("Roblox Studio client area is too small")
        return None
    return window


def _unique_rects(windows: list[WindowInfo]) -> list[WindowInfo]:
    seen: set[tuple[int, int, int, int]] = set()
    unique: list[WindowInfo] = []
    for window in windows:
        if window.rect in seen:
            continue
        seen.add(window.rect)
        unique.append(window)
    return unique


def find_viewport_by_size(descendants: list[WindowInfo], size: tuple[int, int]) -> tuple[WindowInfo | None, str | None]:
    width, height = size

    def matches(tolerance: int) -> list[WindowInfo]:
        return _unique_rects(
            [
                window
                for window in descendants
                if window.visible
                and window.class_name.startswith("Qt")
                and abs(window.client_width - width) <= tolerance
                and abs(window.client_height - height) <= tolerance
                and window.width >= 8
                and window.height >= 8
            ]
        )

    candidates = matches(0) or matches(1)
    if not candidates:
        return None, f"no visible Studio child window matches viewport {width}x{height}"
    if len(candidates) > 1:
        return None, f"viewport {width}x{height} matches multiple distinct Studio child windows"
    return candidates[0], None


def find_viewport_auto(root: WindowInfo, descendants: list[WindowInfo]) -> tuple[WindowInfo | None, str | None]:
    positive_visible = [
        window for window in descendants if window.visible and window.width >= 32 and window.height >= 32
    ]
    visible_children: dict[int, int] = {}
    for window in positive_visible:
        visible_children[window.parent] = visible_children.get(window.parent, 0) + 1
    leaves = _unique_rects(
        [
            window
            for window in positive_visible
            if window.class_name.startswith("Qt") and visible_children.get(window.hwnd, 0) == 0
        ]
    )
    if not leaves:
        return None, "no visible leaf Qt child window was found in Roblox Studio"
    leaves.sort(key=lambda window: window.area, reverse=True)
    best = leaves[0]
    client_area = max(1, root.client_width * root.client_height)
    if best.area < client_area * 0.12:
        return None, "largest visible Studio leaf is too small to identify as the game viewport"
    if len(leaves) > 1 and leaves[1].area >= best.area * 0.8:
        return None, "automatic viewport detection is ambiguous between similarly sized Studio panes"
    return best, None


def viewport_relative_to_client(root: WindowInfo, viewport: WindowInfo) -> dict[str, float]:
    return {
        "x": float(viewport.client[0] - root.client[0]),
        "y": float(viewport.client[1] - root.client[1]),
        "width": float(viewport.client_width),
        "height": float(viewport.client_height),
    }


def compute_output_crop(
    viewport_client_rect: dict[str, float],
    client_size: tuple[int, int],
    transform: dict[str, Any],
    base_size: tuple[int, int],
    output_size: tuple[int, int],
) -> tuple[dict[str, int] | None, dict[str, Any], list[str]]:
    errors: list[str] = []
    client_width, client_height = client_size
    source_width = number(transform.get("sourceWidth"))
    source_height = number(transform.get("sourceHeight"))
    if source_width <= 0 or source_height <= 0:
        return None, {}, ["OBS scene item transform does not report source dimensions"]

    rotation = number(transform.get("rotation"))
    bounds_type = transform.get("boundsType")
    if abs(rotation) > 0.001:
        errors.append("OBS source rotation is unsupported for automatic crop")
    if bounds_type not in (None, "", "OBS_BOUNDS_NONE"):
        errors.append(f"OBS source bounds mode {bounds_type} is unsupported for automatic crop")

    crop_left = number(transform.get("cropLeft"))
    crop_top = number(transform.get("cropTop"))
    crop_right = number(transform.get("cropRight"))
    crop_bottom = number(transform.get("cropBottom"))
    visible_source_width = source_width - crop_left - crop_right
    visible_source_height = source_height - crop_top - crop_bottom
    if visible_source_width <= 0 or visible_source_height <= 0:
        errors.append("existing OBS crop consumes the whole window capture")

    scale_x = number(transform.get("scaleX"), float("nan"))
    scale_y = number(transform.get("scaleY"), float("nan"))
    if not math.isfinite(scale_x) or scale_x <= 0:  # missing, non-finite, mirrored, or empty scale
        # OBS reports width as sourceWidth * scaleX; it deliberately ignores crop.
        width = number(transform.get("width"))
        scale_x = width / source_width if source_width > 0 and width > 0 else float("nan")
    if not math.isfinite(scale_y) or scale_y <= 0:
        height = number(transform.get("height"))
        scale_y = height / source_height if source_height > 0 and height > 0 else float("nan")
    if not math.isfinite(scale_x) or not math.isfinite(scale_y) or scale_x <= 0 or scale_y <= 0:
        errors.append("OBS scene item scale is missing, zero, non-finite, or mirrored")

    window_to_source_x = source_width / max(1, client_width)
    window_to_source_y = source_height / max(1, client_height)
    source_x = viewport_client_rect["x"] * window_to_source_x
    source_y = viewport_client_rect["y"] * window_to_source_y
    source_w = viewport_client_rect["width"] * window_to_source_x
    source_h = viewport_client_rect["height"] * window_to_source_y

    if not errors and (
        source_x < crop_left - 0.51
        or source_y < crop_top - 0.51
        or source_x + source_w > source_width - crop_right + 0.51
        or source_y + source_h > source_height - crop_bottom + 0.51
    ):
        errors.append("existing OBS crop intersects the detected game viewport")

    if errors:
        return None, {}, errors

    position_x = number(transform.get("positionX"))
    position_y = number(transform.get("positionY"))
    # OBS alignment is a bitmask: right=2, left=1, bottom=8, top=4; no bit means center.
    alignment = int(number(transform.get("alignment"), 5.0))
    scaled_visible_width = max(0, int(visible_source_width * scale_x))
    scaled_visible_height = max(0, int(visible_source_height * scale_y))
    anchor_x_ratio = 1.0 if alignment & 2 else (0.0 if alignment & 1 else 0.5)
    anchor_y_ratio = 1.0 if alignment & 8 else (0.0 if alignment & 4 else 0.5)
    left_edge = position_x - anchor_x_ratio * scaled_visible_width
    top_edge = position_y - anchor_y_ratio * scaled_visible_height
    canvas_x0 = left_edge + (source_x - crop_left) * scale_x
    canvas_y0 = top_edge + (source_y - crop_top) * scale_y
    canvas_x1 = left_edge + (source_x + source_w - crop_left) * scale_x
    canvas_y1 = top_edge + (source_y + source_h - crop_top) * scale_y

    base_width, base_height = base_size
    output_width, output_height = output_size
    output_scale_x = output_width / base_width if base_width > 0 else 1.0
    output_scale_y = output_height / base_height if base_height > 0 else 1.0
    output_x0 = canvas_x0 * output_scale_x
    output_y0 = canvas_y0 * output_scale_y
    output_x1 = canvas_x1 * output_scale_x
    output_y1 = canvas_y1 * output_scale_y

    outside = (
        output_x0 < -0.001
        or output_y0 < -0.001
        or output_x1 > output_width + 0.001
        or output_y1 > output_height + 0.001
    )
    if outside:
        errors.append(f"derived crop is outside the {output_width}x{output_height} recording frame")

    x = 2 * math.ceil(output_x0 / 2)
    y = 2 * math.ceil(output_y0 / 2)
    right = 2 * math.floor(output_x1 / 2)
    bottom = 2 * math.floor(output_y1 / 2)
    crop = {"x": x, "y": y, "width": right - x, "height": bottom - y}
    if crop["width"] < 8 or crop["height"] < 8:
        errors.append("derived crop is smaller than 8 pixels")

    derivation = {
        "windowToSourceScale": [round(window_to_source_x, 6), round(window_to_source_y, 6)],
        "viewportInSource": [round(source_x, 3), round(source_y, 3), round(source_w, 3), round(source_h, 3)],
        "viewportInCanvas": [round(canvas_x0, 3), round(canvas_y0, 3), round(canvas_x1 - canvas_x0, 3), round(canvas_y1 - canvas_y0, 3)],
        "outputScale": [round(output_scale_x, 6), round(output_scale_y, 6)],
        "obsTransform": {
            "position": [number(transform.get("positionX")), number(transform.get("positionY"))],
            "scale": [scale_x, scale_y],
            "crop": [crop_left, crop_top, crop_right, crop_bottom],
            "alignment": alignment,
        },
    }
    return (None if errors else crop), derivation, errors


def analyze_png(data: bytes, region: tuple[float, float, float, float] | None = None) -> dict[str, float | int]:
    with Image.open(io.BytesIO(data), formats=["PNG"]) as image:
        image_width, image_height = image.size
        if (
            image_width <= 0
            or image_height <= 0
            or image_width > 16384
            or image_height > 16384
            or image_width * image_height > 16_000_000
        ):
            raise ValueError("PNG dimensions are unsupported")
        rgb = image.convert("RGB")

    width, height = image_width, image_height
    if region is not None and image_width >= 16 and image_height >= 16:
        if len(region) != 4 or not all(math.isfinite(value) for value in region):
            raise ValueError("viewport region is invalid")
        left = math.ceil(max(0.0, min(float(image_width), region[0] * image_width)))
        top = math.ceil(max(0.0, min(float(image_height), region[1] * image_height)))
        right = math.floor(max(0.0, min(float(image_width), region[2] * image_width)))
        bottom = math.floor(max(0.0, min(float(image_height), region[3] * image_height)))
        if right - left >= 2 and bottom - top >= 2:
            inset_x = (right - left) * 0.05
            inset_y = (bottom - top) * 0.05
            inner_left = math.ceil(left + inset_x)
            inner_top = math.ceil(top + inset_y)
            inner_right = math.floor(right - inset_x)
            inner_bottom = math.floor(bottom - inset_y)
            if inner_right - inner_left >= 2 and inner_bottom - inner_top >= 2:
                rgb = rgb.crop((inner_left, inner_top, inner_right, inner_bottom))
                width, height = rgb.size

    channels = iter(rgb.tobytes())
    pixel_count = width * height
    black_count = 0
    luminance_sum = 0.0
    for red, green, blue in zip(channels, channels, channels):
        luminance_sum += 0.2126 * red + 0.7152 * green + 0.0722 * blue
        if max(red, green, blue) < 8:
            black_count += 1

    return {
        "width": width,
        "height": height,
        "meanLuminance": round(luminance_sum / max(1, pixel_count), 3),
        "blackRatio": round(black_count / max(1, pixel_count), 6),
    }


def decode_obs_image(image_data: Any) -> bytes:
    if not isinstance(image_data, str) or not image_data:
        raise ValueError("empty screenshot data")
    encoded = image_data.split(",", 1)[1] if image_data.startswith("data:") and "," in image_data else image_data
    return base64.b64decode(encoded, validate=True)


def inspect_black_preview(
    request: RequestFn,
    source_name: str,
    supported_formats: list[str],
    warnings: list[str],
    errors: list[str],
    viewport_region: tuple[float, float, float, float] | None = None,
) -> dict[str, Any]:
    if "png" not in supported_formats:
        warnings.append("OBS PNG screenshots are unavailable; black-frame preview was not verified")
        return {"checked": False, "reason": "png unsupported"}
    response = obs_call(
        request,
        "GetSourceScreenshot",
        {
            "sourceName": source_name,
            "imageFormat": "png",
            "imageWidth": 640,
            "imageHeight": 360,
            "imageCompressionQuality": -1,
        },
        errors,
        required=False,
    )
    if response is None:
        warnings.append("OBS source screenshot failed; black-frame preview was not verified")
        return {"checked": False, "reason": "screenshot unavailable"}
    try:
        stats = analyze_png(decode_obs_image(response.get("imageData")), viewport_region)
    except Exception as exc:
        warnings.append(f"OBS screenshot could not be decoded; black-frame preview was not verified ({type(exc).__name__})")
        return {"checked": False, "reason": "decode failed"}
    stats_dict: dict[str, Any] = dict(stats)
    stats_dict["checked"] = True
    if float(stats["blackRatio"]) >= 0.995 and float(stats["meanLuminance"]) <= 5.0:
        errors.append("OBS source preview is effectively black")
        stats_dict["black"] = True
    else:
        stats_dict["black"] = False
    return stats_dict


def check_target(
    request: RequestFn,
    game: str,
    *,
    repo_root: Path | None = None,
    viewport_size: tuple[int, int] | None = None,
    win32_backend: Any | None = None,
) -> dict[str, Any]:
    """Probe OBS and Win32 read-only state, returning a capture crop when unambiguous.

    `request` is normally the bound `ObsClient._request(request_type, payload=None)`
    method from obs_capture_bridge.py. No OBS setting or recording state is changed.
    """
    root_path = (repo_root or Path(__file__).resolve().parents[1]).resolve()
    errors: list[str] = []
    warnings: list[str] = []
    result: dict[str, Any] = {"ok": False, "game": game, "errors": errors, "warnings": warnings}

    version = obs_call(request, "GetVersion", None, errors)
    scenes = obs_call(request, "GetSceneList", None, errors)
    video = obs_call(request, "GetVideoSettings", None, errors)
    if scenes is None or video is None:
        return result

    scene_name = scenes.get("currentProgramSceneName")
    if not isinstance(scene_name, str) or not scene_name:
        errors.append("OBS has no current program scene")
        return result
    result["scene"] = scene_name

    base_width = int(number(video.get("baseWidth")))
    base_height = int(number(video.get("baseHeight")))
    output_width = int(number(video.get("outputWidth")))
    output_height = int(number(video.get("outputHeight")))
    fps_numerator = number(video.get("fpsNumerator"))
    fps_denominator = number(video.get("fpsDenominator"), 1.0) or 1.0
    fps = fps_numerator / fps_denominator if fps_numerator > 0 else 0.0
    result["fps"] = round(fps, 3)
    result["resolution"] = {
        "base": [base_width, base_height],
        "output": [output_width, output_height],
    }
    if base_width <= 0 or base_height <= 0 or output_width <= 0 or output_height <= 0:
        errors.append("OBS video settings report an invalid resolution")
    if fps <= 0:
        errors.append("OBS video settings report an invalid frame rate")
    elif fps < 59.94:
        warnings.append(f"OBS output is {fps:g} fps; 60 fps is recommended")

    mode_response = obs_call(
        request,
        "GetProfileParameter",
        {"parameterCategory": "Output", "parameterName": "Mode"},
        errors,
        required=False,
    )
    mode = "Simple"
    if mode_response:
        mode = str(mode_response.get("parameterValue") or mode_response.get("defaultParameterValue") or "Simple")
    format_category = "SimpleOutput" if mode.casefold().startswith("simple") else "AdvOut"
    format_response = obs_call(
        request,
        "GetProfileParameter",
        {"parameterCategory": format_category, "parameterName": "RecFormat2"},
        errors,
        required=False,
    )
    recording_format = None
    if format_response:
        recording_format = format_response.get("parameterValue") or format_response.get("defaultParameterValue")
    if isinstance(recording_format, str) and recording_format:
        result["format"] = recording_format
        if recording_format != "hybrid_mp4":
            warnings.append(f"OBS recording format is {recording_format}; hybrid_mp4 is recommended")
    else:
        warnings.append("OBS recording format could not be determined")

    item_list = obs_call(request, "GetSceneItemList", {"sceneName": scene_name}, errors)
    if item_list is None:
        return result
    items = item_list.get("sceneItems")
    if not isinstance(items, list):
        errors.append("OBS scene item list is malformed")
        return result
    capture_items = [item for item in items if isinstance(item, dict) and item.get("inputKind") == "window_capture"]
    if not capture_items:
        errors.append(f"current OBS scene '{scene_name}' has no window_capture source")
        return result

    expected_title = expected_window_title(root_path, game)
    correct: list[dict[str, Any]] = []
    wrong_targets: list[str] = []
    for item in capture_items:
        source_name = item.get("sourceName")
        item_id = item.get("sceneItemId")
        if not isinstance(source_name, str) or not isinstance(item_id, int):
            continue
        enabled_response = obs_call(
            request,
            "GetSceneItemEnabled",
            {"sceneName": scene_name, "sceneItemId": item_id},
            errors,
            required=False,
        )
        enabled = bool(
            (enabled_response or {}).get("sceneItemEnabled", item.get("sceneItemEnabled", False))
        )
        settings_response = obs_call(request, "GetInputSettings", {"inputName": source_name}, errors, required=False)
        parsed = parse_window_capture_setting((settings_response or {}).get("inputSettings", {}).get("window"))
        if parsed is None:
            wrong_targets.append(f"{source_name} (unreadable target)")
            continue
        same_title = normalize_window_title(parsed["title"]) == normalize_window_title(expected_title)
        is_studio_exe = "robloxstudio" in parsed["executable"].casefold()
        if same_title and is_studio_exe:
            correct.append({"item": item, "sourceName": source_name, "enabled": enabled, "target": parsed})
        else:
            wrong_targets.append(parsed["title"])

    if not correct:
        detail = f"; found target(s): {', '.join(wrong_targets[:3])}" if wrong_targets else ""
        errors.append(f"no enabled-or-disabled window_capture targets {game}.rbxl in the current scene{detail}")
        return result
    if len(correct) > 1:
        errors.append("multiple window_capture sources target the correct Studio window")
        return result
    selected = correct[0]
    if not selected["enabled"]:
        errors.append("the correct Studio window_capture source is disabled in the current scene")
        return result

    item = selected["item"]
    source_name = selected["sourceName"]
    item_id = item["sceneItemId"]
    result["source"] = source_name
    result["sceneItemId"] = item_id

    active = obs_call(request, "GetSourceActive", {"sourceName": source_name}, errors, required=False)
    if active is not None:
        if active.get("videoActive") is False:
            errors.append("OBS window capture is not active; the target window may be missing or hidden")
        if active.get("videoShowing") is False:
            errors.append("OBS window capture video is not showing in the current scene")

    transform_response = obs_call(
        request,
        "GetSceneItemTransform",
        {"sceneName": scene_name, "sceneItemId": item_id},
        errors,
    )
    transform = (transform_response or {}).get("sceneItemTransform")
    if not isinstance(transform, dict):
        errors.append("OBS scene item transform is unavailable")
        return result
    source_width = int(number(transform.get("sourceWidth")))
    source_height = int(number(transform.get("sourceHeight")))
    result["resolution"]["source"] = [source_width, source_height]

    backend = win32_backend
    if backend is None:
        try:
            backend = Win32Backend()
        except Exception as exc:
            errors.append(f"Win32 inspection is unavailable ({type(exc).__name__})")
            return result
    studio_window = select_studio_window(backend, expected_title, errors)
    if studio_window is None:
        return result
    try:
        descendants = backend.descendants(studio_window.hwnd)
    except Exception as exc:
        errors.append(f"Win32 child window enumeration failed ({type(exc).__name__})")
        return result

    if viewport_size is not None:
        viewport, viewport_error = find_viewport_by_size(descendants, viewport_size)
        detection_method = f"--viewport {viewport_size[0]}x{viewport_size[1]}"
    else:
        viewport, viewport_error = find_viewport_auto(studio_window, descendants)
        detection_method = "win32-largest-visible-leaf"
    if viewport is None:
        errors.append(viewport_error or "game viewport could not be located")
        return result

    viewport_rect = viewport_relative_to_client(studio_window, viewport)
    result["viewport"] = {
        "method": detection_method,
        "window": [viewport.rect[0], viewport.rect[1], viewport.rect[2], viewport.rect[3]],
        "relativeToClient": [viewport_rect["x"], viewport_rect["y"], viewport_rect["width"], viewport_rect["height"]],
        "hwnd": viewport.hwnd,
    }

    crop, derivation, crop_errors = compute_output_crop(
        viewport_rect,
        (studio_window.client_width, studio_window.client_height),
        transform,
        (base_width, base_height),
        (output_width, output_height),
    )
    errors.extend(crop_errors)
    if derivation:
        derivation["studioClient"] = [studio_window.client_width, studio_window.client_height]
        derivation["viewportWindow"] = [viewport.client_width, viewport.client_height]
        result["cropDerivation"] = derivation
    if crop is not None:
        result["crop"] = f"{crop['width']}:{crop['height']}:{crop['x']}:{crop['y']}"

    supported_formats = []
    if version and isinstance(version.get("supportedImageFormats"), list):
        supported_formats = [str(fmt) for fmt in version["supportedImageFormats"]]
    viewport_region = (
        viewport_rect["x"] / studio_window.client_width,
        viewport_rect["y"] / studio_window.client_height,
        (viewport_rect["x"] + viewport_rect["width"]) / studio_window.client_width,
        (viewport_rect["y"] + viewport_rect["height"]) / studio_window.client_height,
    )
    result["preview"] = inspect_black_preview(
        request,
        source_name,
        supported_formats,
        warnings,
        errors,
        viewport_region,
    )

    result["ok"] = not errors
    return result


def check_project_http_enabled(repo_root: Path, game: str) -> dict[str, Any]:
    path = repo_root / "games" / game / "default.project.json"
    result: dict[str, Any] = {"path": path.as_posix(), "ok": False, "httpEnabled": None}
    try:
        project = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        result["error"] = "project file is missing"
        return result
    except (OSError, json.JSONDecodeError):
        result["error"] = "project file is unreadable or invalid JSON"
        return result
    tree = project.get("tree") if isinstance(project, dict) else None
    service = tree.get("HttpService") if isinstance(tree, dict) else None
    properties = service.get("$properties") if isinstance(service, dict) else None
    enabled = properties.get("HttpEnabled") if isinstance(properties, dict) else None
    result["httpEnabled"] = enabled
    result["ok"] = enabled is True
    if enabled is not True:
        result["error"] = "tree.HttpService.$properties.HttpEnabled is not true"
    return result


def check_bridge_health(port: int, timeout: float = 2.5) -> dict[str, Any]:
    url = f"http://127.0.0.1:{port}/health"
    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:
            payload = json.loads(response.read().decode("utf-8"))
            return {
                "ok": response.status == 200
                and payload.get("ok") is True
                and payload.get("connected") is True
                and payload.get("dryRun") is False,
                "statusCode": response.status,
                "response": payload,
            }
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError) as exc:
        return {"ok": False, "error": type(exc).__name__}


def check_tool(name: str) -> dict[str, Any]:
    try:
        path = media_tool(name)
    except MediaError:
        return {"ok": False, "error": "not found on PATH or failed -version"}
    try:
        completed = subprocess.run(
            [path, "-version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"ok": False, "path": path, "error": type(exc).__name__}
    first_line = (completed.stdout or "").splitlines()[0] if completed.stdout else ""
    return {"ok": completed.returncode == 0, "path": path, "version": first_line, "exitCode": completed.returncode}


def run_preflight(args: argparse.Namespace) -> dict[str, Any]:
    repo_root = Path(__file__).resolve().parents[1]
    from dotenv import load_dotenv

    load_dotenv(repo_root / ".env")

    from obs_capture_bridge import ObsClient, env_int

    game = args.game
    viewport_size = parse_viewport(args.viewport) if args.viewport else None
    obs = ObsClient(
        host=os.environ.get("OBS_WS_HOST") or "127.0.0.1",
        port=env_int("OBS_WS_PORT", 4455),
        password=os.environ.get("OBS_WS_PASSWORD") or "",
    )
    try:
        result = check_target(obs._request, game, repo_root=repo_root, viewport_size=viewport_size)
        try:
            record_status = obs.get_record_status()
        except Exception:
            record_status = None
        if isinstance(record_status, dict):
            output_active = record_status.get("outputActive") is True
            result["recordStatus"] = {"outputActive": output_active}
            if output_active:
                result["errors"].append("OBS recording is already active; stop it before starting a capture")
    finally:
        obs.close()

    errors: list[str] = result["errors"]
    warnings: list[str] = result["warnings"]

    bridge_port = env_int("CAPTURE_BRIDGE_PORT", DEFAULT_BRIDGE_PORT)
    bridge = check_bridge_health(bridge_port)
    result["bridge"] = bridge
    if not bridge.get("ok"):
        errors.append(f"capture bridge health check failed on 127.0.0.1:{bridge_port}")

    project = check_project_http_enabled(repo_root, game)
    result["project"] = project
    if not project.get("ok"):
        errors.append(f"{game} project HttpEnabled check failed: {project.get('error', 'unknown error')}")

    if args.http_enabled == "true":
        result["liveHttp"] = {"status": "passed-explicitly", "httpEnabled": True}
    elif args.http_enabled == "false":
        result["liveHttp"] = {"status": "failed-explicitly", "httpEnabled": False}
        errors.append("live Studio HTTP was explicitly reported disabled")
    else:
        result["liveHttp"] = {"status": "unverified", "httpEnabled": None}
        warnings.append("live Studio HTTP state is unverified; pass --http-enabled true only after confirming it in the running game")

    tools = {name: check_tool(name) for name in ("ffmpeg", "ffprobe")}
    result["tools"] = tools
    for name, tool in tools.items():
        if not tool.get("ok"):
            errors.append(f"{name} is unavailable or failed -version")

    result["ok"] = not errors
    return result


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Read-only OBS/Studio capture preflight and crop locator")
    parser.add_argument("--game", help="game name, for example sandbox")
    parser.add_argument("--viewport", help="Studio Camera.ViewportSize as WxH, for example 1079x804")
    parser.add_argument(
        "--http-enabled",
        choices=("true", "false"),
        help="explicitly report whether the live running game has HTTP enabled",
    )
    parser.add_argument("--self-test", action="store_true", help="run offline mock tests and exit")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.self_test:
        import test_capture_doctor

        return test_capture_doctor.run_tests()
    if not args.game or not GAME_RE.fullmatch(args.game):
        result = {"ok": False, "errors": ["--game is required and must be a safe game path component"], "warnings": []}
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
        return 1
    try:
        result = run_preflight(args)
    except ValueError as exc:
        result = {"ok": False, "game": args.game, "errors": [str(exc)], "warnings": []}
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
