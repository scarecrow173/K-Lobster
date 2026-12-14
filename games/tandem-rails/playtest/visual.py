"""Portable per-seat rendering of structured Lune playtest state."""
from PIL import Image, ImageDraw, ImageFont


LANES = {"Left": -1, "Center": 0, "Right": 1}
PINGS = {
    "← 左": "Left",
    "→ 右": "Right",
    "↑ 中央": "Center",
    "左": "Left",
    "右": "Right",
    "中央": "Center",
    "ジャンプ": "Jump",
    "ガード": "Guard",
}


def lane_index(value):
    if isinstance(value, str):
        return LANES.get(value, 0)
    if isinstance(value, (int, float)):
        return max(-1, min(1, round(value)))
    return 0


def lane_name(value):
    return {-1: "Left", 0: "Center", 1: "Right"}[lane_index(value)]


def ping_name(value):
    text = str(value or "").rstrip("！!")
    if text in PINGS:
        return PINGS[text]
    for source, target in PINGS.items():
        text = text.replace(source, target)
    for arrow in ("←", "→", "↑"):
        text = text.replace(arrow, "")
    text = " ".join(text.split())
    return text if text and text.isascii() else "Signal"


def number(value, digits=1):
    return f"{value:.{digits}f}" if isinstance(value, (int, float)) else "--"


def render(path, mode, request):
    v = request["view"]
    role = request["role"]
    event = request["event"]
    im = Image.new("RGB", (960, 540), "#102334")
    draw = ImageDraw.Draw(im)
    head = ImageFont.load_default(size=18)
    label = ImageFont.load_default(size=16)
    small = ImageFont.load_default(size=13)
    big = ImageFont.load_default(size=34)

    def centered(x, y, text, font, fill):
        box = draw.textbbox((0, 0), text, font=font)
        draw.text((x - (box[2] - box[0]) / 2, y), text, font=font, fill=fill)

    def spread(y):
        t = max(0, min(1, (y - 100) / 410))
        return 55 + 125 * t

    def x_at(lane, y):
        return 480 + lane * spread(y)

    draw.rectangle((0, 0, 960, 66), fill="#081522")
    header = (f"{role}  |  {mode}  |  {number(v.get('elapsed'))}s  |  "
              f"Lives {v.get('lives', '--')}  |  Score {v.get('score', '--')}  |  "
              f"Level {v.get('level', '--')}  |  Combo {v.get('combo', '--')}")
    draw.text((18, 12), header, font=head, fill="#f3f7fb")
    draw.text((18, 39), event.upper(), font=small, fill="#86c5ff")

    road = [(x_at(-1.5, 100), 100), (x_at(1.5, 100), 100),
            (x_at(1.5, 510), 510), (x_at(-1.5, 510), 510)]
    draw.polygon(road, fill="#263746")
    for lane in (-0.5, 0.5):
        draw.line((x_at(lane, 100), 100, x_at(lane, 510), 510), fill="#d7e7f2", width=3)
    for y in range(125, 505, 38):
        draw.line((x_at(-1.5, y), y, x_at(1.5, y), y), fill="#334a5a", width=2)
    for lane, text in ((-1, "LEFT"), (0, "CENTER"), (1, "RIGHT")):
        centered(x_at(lane, 500), 486, text, small, "#dcecf6")

    if role == "Rear":
        cx, cy = 480, 178
        draw.arc((cx + 35, cy + 8, cx + 100, cy + 70), 250, 40, fill="#05090e", width=9)
        draw.ellipse((cx - 50, cy - 2, cx + 50, cy + 42), fill="#05090e", outline="#53616c", width=2)
        draw.ellipse((cx - 31, cy - 34, cx + 31, cy + 18), fill="#05090e", outline="#53616c", width=2)
        draw.polygon(((cx - 25, cy - 25), (cx - 18, cy - 51), (cx - 7, cy - 29)), fill="#05090e")
        draw.polygon(((cx + 25, cy - 25), (cx + 18, cy - 51), (cx + 7, cy - 29)), fill="#05090e")
        draw.ellipse((cx - 16, cy - 17, cx - 8, cy - 9), fill="#ffd45c")
        draw.ellipse((cx + 8, cy - 17, cx + 16, cy - 9), fill="#ffd45c")

    if role == "Front":
        markers = [
            ("nextLane", "NEXT", "#48a8ff"),
            ("bonusLane", "BONUS", "#f6c344"),
            ("recoveryLane", "HEAL", "#4ed27b"),
        ]
        for order, (key, text, color) in enumerate(markers):
            if key not in v:
                continue
            y = 238 + order * 43
            x = x_at(lane_index(v.get(key)), y)
            if text == "NEXT":
                draw.ellipse((x - 13, y - 13, x + 13, y + 13), fill=color, outline="#ffffff", width=2)
            elif text == "BONUS":
                draw.polygon(((x, y - 15), (x + 15, y), (x, y + 15), (x - 15, y)), fill=color, outline="#ffffff")
            else:
                draw.rectangle((x - 13, y - 13, x + 13, y + 13), fill=color, outline="#ffffff", width=2)
                draw.line((x - 7, y, x + 7, y), fill="#ffffff", width=3)
                draw.line((x, y - 7, x, y + 7), fill="#ffffff", width=3)
            draw.text((x + 19, y - 9), text, font=small, fill="#ffffff")

    cart_x = x_at(lane_index(v.get("lane")), 420)
    draw.rounded_rectangle((cart_x - 43, 388, cart_x + 43, 438), radius=10,
                           fill="#e88735", outline="#ffffff", width=3)
    draw.polygon(((cart_x - 25, 388), (cart_x - 15, 373), (cart_x - 5, 388)), fill="#e88735", outline="#ffffff")
    draw.polygon(((cart_x + 25, 388), (cart_x + 15, 373), (cart_x + 5, 388)), fill="#e88735", outline="#ffffff")
    draw.ellipse((cart_x - 19, 404, cart_x - 9, 414), fill="#102334")
    draw.ellipse((cart_x + 9, 404, cart_x + 19, 414), fill="#102334")
    draw.ellipse((cart_x - 34, 431, cart_x - 18, 447), fill="#101013", outline="#dcecf6")
    draw.ellipse((cart_x + 18, 431, cart_x + 34, 447), fill="#101013", outline="#dcecf6")

    def panel(title_text, lines):
        draw.rounded_rectangle((630, 82, 942, 222), radius=8, fill="#132b3d", outline="#4e7894", width=2)
        draw.text((646, 96), title_text, font=head, fill="#ffffff")
        for index, line in enumerate(lines):
            draw.text((646, 130 + index * 26), line, font=label, fill="#cde4f4")

    if event == "start":
        panel("ROUND START", [f"Lane: {lane_name(v.get('lane'))}", "Observe your own signals"])
    elif role == "Front" and event == "track":
        lines = []
        if "nextLane" in v:
            lines.append(f"Next lane: {lane_name(v.get('nextLane'))}")
        if "bonusLane" in v:
            lines.append(f"Bonus lane: {lane_name(v.get('bonusLane'))}")
        if "recoveryLane" in v:
            lines.append(f"Recovery lane: {lane_name(v.get('recoveryLane'))}")
        panel("TRACK SIGNAL", lines[:3])
    elif role == "Front" and event == "return":
        panel("CENTER RETURN", [f"Return by: {number(v.get('returnAt'))}s"])
    elif role == "Rear" and event == "steer":
        panel("PARTNER SIGNAL", [f"Direction: {ping_name(v.get('ping'))}"])
    elif role == "Front" and event == "defend":
        lines = [f"Defense signal: {ping_name(v.get('ping'))}"]
        if "secondsLeft" in v:
            lines.append(f"Seconds left: {number(v.get('secondsLeft'))}")
        panel("DEFENSE SIGNAL", lines)

    if role == "Front" and "returnAt" in v and event != "return":
        draw.rounded_rectangle((330, 74, 630, 108), radius=6, fill="#264f70", outline="#86c5ff")
        centered(480, 82, "RETURN TO CENTER", label, "#ffffff")

    if role == "Rear" and event == "cat":
        attack = str(v.get("attack", "Attack")).upper()
        color = "#d94b42" if attack == "TACKLE" else "#d8872f"
        draw.rounded_rectangle((320, 76, 640, 128), radius=8, fill=color, outline="#ffffff", width=3)
        centered(480, 86, attack, big, "#ffffff")

    offers = v.get("offers") if event in ("vote", "choose") else None
    if isinstance(offers, dict):
        if "preference" in v:
            draw.rounded_rectangle((300, 210, 660, 242), radius=6, fill="#273b61", outline="#88a7ff")
            centered(480, 218, f"Partner preference: {v['preference']}", label, "#ffffff")
        colors = {"Risk": "#c84d43", "Steady": "#4388c7", "Recover": "#42a96a"}
        for index, choice in enumerate(("Risk", "Steady", "Recover")):
            offer = offers.get(choice, {})
            x0 = 80 + index * 275
            y0, x1, y1 = 255, x0 + 240, 382
            draw.rounded_rectangle((x0, y0, x1, y1), radius=9, fill="#162c3c",
                                   outline=colors[choice], width=4)
            centered(x0 + 120, y0 + 12, choice, head, "#ffffff")
            draw.text((x0 + 18, y0 + 48), f"Difficulty: {offer.get('level', '--')}", font=label, fill="#dcecf6")
            draw.text((x0 + 18, y0 + 74), f"Coins/row: {offer.get('coinsPerNormalRow', '--')}", font=label, fill="#dcecf6")
            draw.text((x0 + 18, y0 + 100), f"Healing rows: {offer.get('healingRows', '--')}", font=label, fill="#dcecf6")

    im.save(path, format="PNG")
