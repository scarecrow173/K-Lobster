"""Per-seat perception modes and real Studio screen capture.

Modes are data, screen and screen-data. Visual modes annotate the harness
request with perception, frame and image; model_input shapes that request for
the existing Worker image boundary.
"""
import re
import uuid
from dataclasses import dataclass
from pathlib import Path

DATA = "data"
SCREEN = "screen"
SCREEN_DATA = "screen-data"
PERCEPTION_MODES = frozenset((DATA, SCREEN, SCREEN_DATA))
VISUAL_MODES = frozenset((SCREEN, SCREEN_DATA))
ROLE_RE = re.compile(r"[A-Za-z0-9_-]+\Z")


@dataclass(frozen=True)
class SeatPerception:
    mode: str = DATA
    multimodal: bool = False

    def __post_init__(self):
        if self.mode not in PERCEPTION_MODES:
            raise ValueError(f"unknown perception mode: {self.mode}")
        if type(self.multimodal) is not bool:
            raise ValueError("multimodal capability must be boolean")
        if self.visual and not self.multimodal:
            raise ValueError(f"{self.mode} perception requires a multimodal model")

    @property
    def visual(self):
        return self.mode in VISUAL_MODES


def capable_roles(multimodal, roles):
    if type(multimodal) is bool:
        return set(roles) if multimodal else set()
    if isinstance(multimodal, dict):
        unknown = sorted(set(multimodal) - set(roles))
        if unknown:
            raise ValueError(f"multimodal capability names non-agent seats: {unknown}")
        if any(type(enabled) is not bool for enabled in multimodal.values()):
            raise ValueError("multimodal capability values must be boolean")
        return {role for role, enabled in multimodal.items() if enabled}
    try:
        capable = set(multimodal)
    except TypeError as exc:
        raise ValueError("multimodal capability must be boolean or a role collection") from exc
    if any(not isinstance(role, str) for role in capable):
        raise ValueError("multimodal capability roles must be strings")
    unknown = sorted(capable - set(roles))
    if unknown:
        raise ValueError(f"multimodal capability names non-agent seats: {unknown}")
    return capable


def parse_perceptions(modes, roles, multimodal=False):
    """Normalize role-to-mode config and enforce image capability once."""
    roles = tuple(roles)
    if modes is None:
        modes = {}
    if not isinstance(modes, dict):
        raise ValueError("perceptions must be a role-to-mode mapping")
    unknown = sorted(set(modes) - set(roles))
    if unknown:
        raise ValueError(f"perception configured for non-agent seats: {unknown}")
    capable = capable_roles(multimodal, roles)
    parsed = {}
    for role in roles:
        try:
            parsed[role] = SeatPerception(modes.get(role, DATA), role in capable)
            if parsed[role].visual and (not isinstance(role, str) or not ROLE_RE.fullmatch(role)):
                raise ValueError("visual Studio perception requires simple role IDs")
        except ValueError as exc:
            raise ValueError(f"{role}: {exc}") from exc
    return parsed


@dataclass(frozen=True)
class CapturedFrame:
    path: Path
    frame: str
    index: int
    capture_id: str


class StudioScreenCapture:
    """Sequential real-screen frames under one run root."""

    def __init__(self, root):
        self.root = Path(root)
        self.counts = {}

    async def capture(self, call, client, role):
        if not ROLE_RE.fullmatch(role):
            raise ValueError("visual Studio perception requires simple role IDs")
        index = self.counts.get(role, 0) + 1
        self.counts[role] = index
        path = self.root / "frames" / role / f"{index:04}.png"
        capture_id = f"KL-perception-{role}-{index}-{uuid.uuid4().hex}"
        data = await call("screen_capture", studio_id=client, capture_id=capture_id)
        if not isinstance(data, bytes) or not data:
            raise RuntimeError("screen_capture did not return image bytes")
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_suffix(".tmp")
        try:
            temporary.write_bytes(data)
            temporary.replace(path)
        except Exception:
            temporary.unlink(missing_ok=True)
            raise
        return CapturedFrame(path, path.relative_to(self.root).as_posix(), index, capture_id)


def annotate_request(request, captured, mode):
    if mode == DATA:
        return request
    if mode not in VISUAL_MODES:
        raise ValueError(f"unknown perception mode: {mode}")
    return dict(request, perception=mode, image=str(captured.path.resolve()), frame=captured.frame)


def visual_input(request, image, mixed):
    """Shape an image observation exactly like the existing Worker visual path."""
    if mixed:
        return dict(request, image=str(image.resolve()))
    return dict(role=request["role"], actions=request["actions"], image=str(image.resolve()))


def model_input(request):
    """Return the current observation shape a multimodal model may receive."""
    mode = request.get("perception", DATA)
    if mode == DATA:
        return dict(request)
    if mode not in VISUAL_MODES:
        raise ValueError(f"unknown perception mode: {mode}")
    image = request.get("image")
    if not isinstance(image, str) or not image:
        raise ValueError("visual perception requires a captured image")
    shaped = visual_input(request, Path(image), mode == SCREEN_DATA)
    shaped.pop("perception", None)
    return shaped
