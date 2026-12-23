"""Bounded per-seat memory for local and Worker agent runs."""
import copy

EPISODE_LIMIT = 8
MAX_ROUNDS = 2
EXPERIENCE_MODES = ("none", "session", "persistent", "fork")
MEMORY_MODES = frozenset(EXPERIENCE_MODES[1:])
STATE_FIELDS = ("belief", "knowledge", "emotion", "partnerTrust", "reflection")
TEXT = {"type": "string"}


def normalize_mode(value):
    if value is None or value is False:
        return "none"
    if value is True:
        # The original boolean opt-in carried memory into a mutually chosen retry.
        return "session"
    if isinstance(value, str) and value in EXPERIENCE_MODES:
        return value
    raise ValueError(f"experience must be one of {EXPERIENCE_MODES}")


def uses_memory(mode):
    return normalize_mode(mode) in MEMORY_MODES


def parse_modes(default, roles, overrides=None):
    default = normalize_mode(default)
    roles = tuple(roles)
    if overrides is None:
        overrides = {}
    if not isinstance(overrides, dict) or not all(isinstance(role, str) for role in overrides):
        raise ValueError("seat experience overrides expect role names")
    unknown = sorted(set(overrides) - set(roles))
    if unknown:
        raise ValueError(f"experience override for unknown seat: {unknown}")
    return {role: normalize_mode(overrides.get(role, default)) for role in roles}


def continuation(modes, decisions):
    memory = {role: mode for role, mode in modes.items() if uses_memory(mode)}
    if not memory:
        return None
    if all(decisions[role]["choice"] == "retry" for role in memory):
        return "session"
    return None


def obj(**fields):
    return dict(type="object", properties=fields, required=list(fields), additionalProperties=False)


STATE_SCHEMA = obj(**dict.fromkeys(STATE_FIELDS, TEXT))
RETRY_SCHEMA = obj(choice=dict(type="string", enum=["retry", "leave"]), reason=TEXT)

STATE_PROMPT = (
    "Update this player seat's continuing experience state. Use only the previous state, "
    "this seat's own episodes, and the current observation. Never use or infer the partner's "
    "private observations. Write every field as short Japanese plain text. belief is what the "
    "player currently thinks is happening, knowledge is durable learned information, emotion is "
    "the player's current feeling, partnerTrust is trust in the partner, and reflection is the "
    "meaning of the latest life loss. If there is no new life loss, keep the previous reflection "
    "or write なし. Return JSON.\n"
)

LOSS_PROMPT = (
    "\nA life was just lost before this action. reflection must name the likely cause visible "
    "in this seat's evidence and one concrete adjustment for the next opportunity."
)

RETRY_PROMPT = (
    "Using only this seat's memory and the public outcome, decide whether this player wants to "
    "retry the same game once more or leave. Give choice as retry or leave and a short concrete "
    "Japanese reason grounded in the memory. Do not use the partner's private observations. Return JSON.\n"
)


def checked_state(value):
    if (not isinstance(value, dict) or set(value) != set(STATE_FIELDS)
            or any(not isinstance(value[key], str) or not value[key].strip() for key in STATE_FIELDS)):
        raise ValueError("invalid experience state")
    return {key: value[key] for key in STATE_FIELDS}


def compact_request(request):
    keys = ("role", "event", "question", "view", "actions", "budget")
    return copy.deepcopy({key: request[key] for key in keys if key in request})


class SeatExperience:
    def __init__(self, model, rules, player, seed=None, episode_limit=EPISODE_LIMIT):
        self.model = model
        self.rules = rules
        self.player = copy.deepcopy(player)
        self.episode_limit = episode_limit
        self.state = dict.fromkeys(STATE_FIELDS, "")
        self.episodes = []
        self.revision = 0
        self.initialized = False
        self.seen_lives = None
        if seed is not None:
            self.load(seed)

    def load(self, seed):
        if not isinstance(seed, dict) or not isinstance(seed.get("episodes"), list):
            raise ValueError("invalid carried experience")
        self.state = checked_state({key: seed.get(key) for key in STATE_FIELDS})
        episodes = copy.deepcopy(seed["episodes"][-self.episode_limit:])
        role = self.player["role"]
        if any(not isinstance(item, dict) or item.get("role") != role for item in episodes):
            raise ValueError("carried experience contains another seat")
        self.episodes = episodes
        self.initialized = True

    def snapshot(self):
        return copy.deepcopy(dict(self.state, episodes=self.episodes))

    def prepare(self, request):
        if request.get("role") != self.player["role"] or not isinstance(request.get("view"), dict):
            raise ValueError("experience request does not match the seat")
        view = request["view"]
        lives = view.get("lives")
        triggers = []
        if self.seen_lives is None:
            if not self.initialized:
                triggers.append("start")
        elif lives != self.seen_lives:
            triggers.append("loss" if type(lives) in (int, float) and type(self.seen_lives) in (int, float)
                            and lives < self.seen_lives else "lives")
        if view.get("ping") and request.get("event") in ("defend", "steer"):
            triggers.append("ping")
        triggers = list(dict.fromkeys(triggers))
        revision = self.revise(request, triggers) if triggers else None
        self.seen_lives = lives
        return revision

    def revise(self, request, triggers):
        previous = copy.deepcopy(self.state)
        data = dict(player=self.player, previous=previous, episodes=copy.deepcopy(self.episodes),
                    current=compact_request(request), trigger=triggers)
        if self.seen_lives is not None and request["view"].get("lives") != self.seen_lives:
            data["lifeChange"] = dict(before=self.seen_lives, after=request["view"].get("lives"))
        prompt = STATE_PROMPT + self.rules
        if "loss" in triggers:
            prompt += LOSS_PROMPT
        answer = checked_state(self.model.ask(prompt, data, STATE_SCHEMA, 384))
        self.state = answer
        self.initialized = True
        self.revision += 1
        return dict(role=self.player["role"], revision=self.revision, trigger=triggers,
                    at=request["view"].get("elapsed"), state=self.snapshot())

    def record(self, turn):
        view = copy.deepcopy(turn.get("view", {}))
        episode = dict(role=turn["role"], event=turn["event"], action=turn["action"],
                       at=view.get("elapsed"), lives=view.get("lives"), view=view)
        if turn.get("missedDeadline"):
            episode["missedDeadline"] = True
        if turn.get("intent"):
            episode["intent"] = turn["intent"]
        self.episodes.append(episode)
        del self.episodes[:-self.episode_limit]

    def reflect_on_loss(self, outcome):
        losses = []
        following = outcome["lives"]
        for episode in reversed(self.episodes):
            if episode["event"] == "outcome":
                break
            lives = episode.get("lives")
            if type(lives) is int and lives > following:
                losses.append(dict(turn=episode, laterLives=following))
            if type(lives) is int:
                following = lives
        if not losses:
            return
        losses.reverse()
        priorities = ["protect remaining lives", "coordinate earlier", "allow more reaction time",
                      "pursue rewards", "keep current priorities"]
        prompt = ("These observations preceded life losses. They do not establish a cause. "
                  "Select a 1-based observation index and a priority to try next round consistent with "
                  "your motive. A missedDeadline is not voluntary. Keep your priorities if uncertain.\n"
                  + self.rules)
        schema = obj(turn=dict(type="integer", minimum=1, maximum=len(losses)),
                     priority=dict(type="string", enum=priorities))
        answer = self.model.ask(prompt, dict(player=self.player, losses=losses), schema, 96)
        loss = losses[answer["turn"] - 1]
        turn = loss["turn"]
        status = "deadline missed" if turn.get("missedDeadline") else turn["action"]
        self.state["reflection"] = (f"At {turn['at']}s, {turn['event']}: {status}. "
                                    f"Lives {turn['lives']} to {loss['laterLives']}. Cause uncertain. "
                                    f"Next priority to test: {answer['priority']}.")

    def finish(self, outcome):
        data = dict(player=self.player, memory=self.snapshot(), outcome=copy.deepcopy(outcome))
        # The final loss has no following decision to trigger prepare().
        if outcome.get("clear") is False and outcome.get("lives") == 0:
            self.reflect_on_loss(outcome)
            data = dict(data, memory=self.snapshot())
        return self.model.ask(RETRY_PROMPT + self.rules, data, RETRY_SCHEMA, 192)

    def carried(self, outcome, decision):
        carried = self.snapshot()
        episode = dict(role=self.player["role"], event="outcome", at=outcome.get("elapsed"),
                       outcome=copy.deepcopy(outcome), decision=copy.deepcopy(decision))
        carried["episodes"].append(episode)
        del carried["episodes"][:-self.episode_limit]
        return carried
