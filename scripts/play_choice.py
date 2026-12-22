"""Score a closed action set with one constrained token, without generating a plan."""
import hashlib
import json
import math
import string
import time
from concurrent.futures import ThreadPoolExecutor, TimeoutError
from functools import partial
from http.client import HTTPConnection

from play_contract import describe


def distribution(reply, actions):
    if reply["truncated"] or reply["tokens_predicted"] != 1:
        raise ValueError("incomplete choice inference")
    rows = reply["completion_probabilities"][0]["top_probs"]
    labels = string.ascii_uppercase[:len(actions)]
    probs = {row["token"]: row["prob"] for row in rows}
    if (len(rows) != len(actions) or set(probs) != set(labels)
            or not all(type(p) in (float, int) and 0 <= p <= 1 for p in probs.values())
            or not math.isclose(sum(probs.values()), 1, abs_tol=1e-5)):
        raise ValueError("expected a complete probability distribution over offered labels")
    return {action: probs[label] for label, action in zip(labels, actions)}


def classify(port, rules, strategy, request):
    actions = request["actions"]
    if not 1 <= len(actions) <= 26 or len(set(actions)) != len(actions):
        raise ValueError("choice requires 1-26 distinct actions")
    labels = string.ascii_uppercase[:len(actions)]
    criteria = request.get("criteria", {})
    options = "\n".join(f"{label}: {action} {criteria.get(action, '')}" for label, action in zip(labels, actions))
    state = json.dumps({k: request[k] for k in ("role", "event", "view")}, ensure_ascii=False)
    question = request.get("question", "Which action best implements this strategy now?")
    prompt = (f"Game rules:\n{rules}\nYour strategy: {json.dumps(strategy, ensure_ascii=False)}\nCurrent observation: {state}\n"
              f"{question} Select one letter only.\n{options}")
    if request.get("semantic"):
        options = "\n".join(f"{label}. {criteria[action]}" for label, action in zip(labels, actions))
        prompt = (f"{describe(request, strategy)}\n{question}\n{options}\n"
                  "Choose the effect that fulfills the task given the observed facts. Reply with one letter.")
    conn = HTTPConnection("127.0.0.1", port, timeout=30)
    try:
        template = dict(messages=[dict(role="user", content=prompt)], chat_template_kwargs={"enable_thinking": False})
        conn.request("POST", "/apply-template", json.dumps(template), {"Content-Type": "application/json"})
        formatted = json.loads(conn.getresponse().read())["prompt"]
        # llama.cpp may skip grammar masking if a first draw is legal. An equal
        # logit shift keeps all labels in top-N without changing their odds.
        body = dict(prompt=formatted, n_predict=1, logit_bias=[[label, 80] for label in labels],
                    grammar=f"root ::= [{labels}]", temperature=1,
                    n_probs=len(actions), post_sampling_probs=True, samplers=["temperature"], cache_prompt=True)
        conn.request("POST", "/completion", json.dumps(body), {"Content-Type": "application/json"})
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"choice inference HTTP {response.status}")
        return distribution(json.loads(response.read()), actions)
    finally:
        conn.close()


def warm_choice(port):
    classify(port, "", {}, dict(role="test", event="warmup", actions=["A", "B"], view={}, semantic=True,
                                criteria={"A": "first", "B": "second"}))


def loss_probability(name, value):
    if type(value) not in (int, float) or not 0 <= value <= 1 or not math.isfinite(value):
        raise ValueError(f"{name} must be a finite probability in [0, 1]")
    return float(value)


def loss_draw(seed, seat, event, elapsed, stage):
    if type(elapsed) is float and elapsed.is_integer():
        elapsed = int(elapsed)
    try:
        key = json.dumps([seed, seat, event, elapsed, stage], ensure_ascii=False,
                         separators=(",", ":"), allow_nan=False)
    except (TypeError, ValueError) as exc:
        raise ValueError("loss draws require JSON-serializable finite keys") from exc
    digest = hashlib.sha256(key.encode("utf-8")).digest()
    return int.from_bytes(digest[:8], "big") / 2**64


class _Prepared:
    """Private internal result coupling a refreshed strategy with worker-side preparation."""

    def __init__(self, strategy, extra):
        self.strategy = strategy
        self.extra = extra


class ChoiceRuntime:
    """One strategy per seat. A real-time turn cannot borrow time from later inputs."""

    warmup_lead = 0.55

    def __init__(self, port, rules, realtime, plan, scorer=None, warmup=None, strategic=(), upper=None, intent_events=(),
                 *, attention_loss=0.0, motor_loss=0.0, seed=0, prepare=None, accept=None):
        if strategic and not upper:
            raise ValueError("strategic decisions require an upper scorer")
        if frozenset(strategic) & frozenset(intent_events):
            raise ValueError("strategic and intent events must not overlap")
        if type(seed) is not int:
            raise ValueError("seed must be an integer")
        self.attention_loss = loss_probability("attention_loss", attention_loss)
        self.motor_loss = loss_probability("motor_loss", motor_loss)
        self.seed = seed
        self.scorer = scorer or partial(classify, port)
        self.upper = upper
        self.strategic = frozenset(strategic)
        self.intent_events = frozenset(intent_events)
        self.warmup = warmup
        self.rules = rules
        self.realtime = realtime
        self.plan = plan
        self.prepare = prepare
        self.accept = accept
        self.plans = {}
        self.updates = {}
        self.observations = {}
        self.epochs = {}
        self.dirty = set()
        self.pool = ThreadPoolExecutor()
        self.scoring = ThreadPoolExecutor(max_workers=1)
        self.deliberation = ThreadPoolExecutor(max_workers=1) if self.strategic else None
        self.origin = None

    def submit_plan(self, role, request, recent):
        prep = self.prepare(role, request) if self.prepare else None
        if prep is None:
            return self.pool.submit(self.plan, role, request, recent)

        def job():
            extra = prep()
            return _Prepared(self.plan(role, request, recent), extra)

        return self.pool.submit(job)

    @staticmethod
    def unwrap(update):
        if isinstance(update, _Prepared):
            return update.strategy, update.extra
        return update, None

    def drain(self):
        applied = {}
        for role, (epoch, future) in list(self.updates.items()):
            del self.updates[role]
            if epoch != self.epochs.get(role):
                continue
            strategy, extra = self.unwrap(future.result())
            self.plans[role] = strategy
            if extra is not None:
                if self.accept:
                    self.accept(role, extra)
                applied.setdefault(role, []).append(extra)
        return applied

    def start(self, roles):
        initial = {role: self.submit_plan(role, None, []) for role in roles}
        self.plans = {role: self.unwrap(future.result())[0] for role, future in initial.items()}
        self.origin = time.monotonic()

    def close(self):
        self.scoring.shutdown(wait=True, cancel_futures=True)
        if self.deliberation:
            self.deliberation.shutdown(wait=True, cancel_futures=True)
        self.pool.shutdown(wait=True, cancel_futures=True)
        for _, future in self.updates.values():
            if not future.cancelled():
                future.result()
        self.updates.clear()

    def loss_hit(self, rate, request, stage):
        return rate > 0 and loss_draw(self.seed, request.get("role"), request.get("event"),
                                      request["view"]["elapsed"], stage) < rate

    def act(self, request, history):
        role = request["role"]
        view = request["view"]
        perceived = request
        attention_miss = bool(view.get("ping")) and self.loss_hit(self.attention_loss, request, "attention")
        if attention_miss:
            perceived_view = dict(view)
            perceived_view.pop("ping", None)
            perceived = dict(request, view=perceived_view)
        at = view["elapsed"]
        warmed = False
        if self.realtime:
            due = self.origin + at
            if self.warmup and due - time.monotonic() >= 1.0:
                time.sleep(max(0, due - self.warmup_lead - time.monotonic()))
                if due - time.monotonic() >= self.warmup_lead - 0.05:
                    self.warmup()
                    warmed = True
            time.sleep(max(0, due - time.monotonic()))
        self.epochs[role] = request.get("epoch")
        if role in self.updates:
            epoch, future = self.updates[role]
            if future.done():
                del self.updates[role]
                update = future.result()
                if epoch == self.epochs[role]:
                    strategy, extra = self.unwrap(update)
                    self.plans[role] = strategy
                    if extra is not None and self.accept:
                        self.accept(role, extra)
        experience_trigger = False
        if self.prepare is not None:
            lives = perceived["view"].get("lives")
            first_observation = role not in self.observations
            previous = self.observations.get(role)
            self.observations[role] = lives
            if first_observation or (lives is not None and previous is not None and lives != previous):
                experience_trigger = True
            if perceived["view"].get("ping") and perceived.get("event") in ("defend", "steer"):
                experience_trigger = True
        if experience_trigger and role in self.updates:
            self.dirty.add(role)
        refresh = (request.get("replan") or experience_trigger or role in self.dirty) and role not in self.updates
        if refresh:
            self.dirty.discard(role)
        if refresh and not self.realtime:
            strategy, extra = self.unwrap(self.submit_plan(role, perceived, history[-4:]).result())
            self.plans[role] = strategy
            if extra is not None and self.accept:
                self.accept(role, extra)
        strategy = self.plans[role]
        use_intent = bool(self.intent_events) and request["event"] in self.intent_events
        if self.intent_events and not use_intent:
            strategy = {k: v for k, v in strategy.items() if k != "intent"}
        start = time.monotonic()
        pending = sum(not future.done() for _, future in self.updates.values())
        deadline = self.origin + at + request["budget"] if self.realtime else None
        expired = self.realtime and start >= deadline
        probs = None
        strategic = request["event"] in self.strategic if self.strategic else False
        if not expired:
            def score():
                if deadline is not None and time.monotonic() >= deadline:
                    return None
                scorer = self.upper if strategic else self.scorer
                return scorer(self.rules, strategy, perceived)
            executor = self.deliberation if strategic else self.scoring
            # A slow image Worker must not occupy the shared local classifier.
            if perceived.get("image"):
                executor = self.pool
            job = executor.submit(score)
            try:
                probs = job.result(timeout=max(0, deadline - time.monotonic()) if self.realtime else None)
            except TimeoutError:
                if job.done() and not job.cancelled():
                    job.result()
                job.cancel()
        now = time.monotonic()
        if probs is not None and (set(probs) != set(perceived["actions"])
                                  or not all(type(p) in (int, float) and 0 <= p <= 1 for p in probs.values())
                                  or not math.isclose(sum(probs.values()), 1, abs_tol=1e-5)):
            raise ValueError("invalid action distribution")
        missed = self.realtime and (probs is None or now > deadline)
        if missed and "Wait" not in perceived["actions"]:
            raise TimeoutError("missed input without a legal Wait")
        intended = "Wait" if missed else max(probs, key=probs.get)
        confidence = None if missed else probs[intended]
        action = intended
        motor_miss = (not missed and intended != "Wait" and "Wait" in perceived["actions"]
                      and self.loss_hit(self.motor_loss, request, "motor"))
        if motor_miss:
            action = "Wait"
        if refresh and self.realtime:
            self.updates[role] = (perceived.get("epoch"), self.submit_plan(role, perceived, history[-4:]))
        result = dict(**perceived, action=action, strategy=strategy, probabilities=probs,
                      decisionTier="intent" if use_intent else "strategic" if strategic else "reflex",
                      confidence=confidence, missedDeadline=missed,
                      pendingStrategies=pending,
                      startLagSeconds=round(start - self.origin - at, 4) if self.realtime else None,
                      deadlineCause=("lateStart" if expired else "scoring") if missed else None,
                      inferenceSeconds=round(now - start, 4), prewarmed=warmed)
        if self.attention_loss:
            result["attentionMiss"] = attention_miss
        if self.motor_loss:
            result["motorMiss"] = motor_miss
        if motor_miss:
            result["intendedAction"] = intended
        return result
