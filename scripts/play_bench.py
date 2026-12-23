"""Paused development probes. Only public observations cross the scorer boundary."""
import argparse
import hashlib
import json
import math
import statistics
import time
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path

import play_agent
import play_choice
import play_contract
import play_decider
import play_nanojev
from play_agent import INTENT_PROMPT, LocalModel, obj, persona_scores, plan_intent, validate


MODES = ("bench-doctor", "evaluate-harness", "bench", "compare")
CONTROLS = ("neutral", "text", "fields", "question", "effects", "combined")
REFERENCES = ("first", "wait", "blind")


def digest(value):
    # Object order matters: it determines candidate and prompt order.
    return hashlib.sha256(json.dumps(value, ensure_ascii=False, allow_nan=False).encode()).hexdigest()


def check(condition, message):
    if not condition:
        raise ValueError(message)


def suite(folder):
    spec = play_contract.read(folder / "benchmark.json")
    config = play_contract.read(folder / "config.json")
    events = play_contract.load(folder, config["roles"])
    motives = play_contract.read(folder / "motives.json")
    check(isinstance(spec, dict) and spec.keys() <= {"version", "split", "hypothesis", "scenarios", "contrast"}
          and spec.get("version") == 1 and spec.get("split") == "development"
          and play_contract.text(spec.get("hypothesis")), "expected v1 development benchmark and hypothesis")
    scenarios = spec.get("scenarios")
    check(isinstance(scenarios, dict) and play_contract.names(scenarios), "expected named scenarios")
    contrast = spec.get("contrast", {})
    if "contrast" in spec:
        check(isinstance(contrast, dict) and set(contrast) == {"low", "high"}
              and all(map(play_contract.text, contrast.values())) and contrast["low"] != contrast["high"],
              "contrast requires distinct low/high goals")
    cases = []
    for name, scenario in scenarios.items():
        check(isinstance(scenario, dict) and scenario.keys() <= {"steps", "personas", "rememberAction"}
              and type(scenario.get("rememberAction", False)) is bool
              and isinstance(scenario.get("steps"), list) and scenario["steps"], f"{name}: expected steps")
        people = scenario.get("personas", config["personas"])
        check(isinstance(people, list) and play_contract.names(people) and len(set(people)) == len(people)
              and all(p in config["personas"] and play_contract.text(motives.get(p)) for p in people),
              f"{name}: invalid personas")
        for index, step in enumerate(scenario["steps"]):
            key = f"{name}/{index}"
            check(isinstance(step, dict) and set(step) in ({"event", "view", "accept"}, {"event", "view", "target"})
                  and play_contract.text(step["event"]) and step["event"] in events, f"{key}: invalid step")
            event = events[step["event"]]
            view = step["view"]
            check(isinstance(view, dict) and view and view.keys() <= event["fields"].keys()
                  and not view.keys() & {"role", "event", "strategy"}, f"{key}: invalid public view")
            actions = list(event["actions"])
            if "accept" in step:
                allowed = step["accept"]
                check(isinstance(allowed, list) and play_contract.names(allowed)
                      and set(allowed) < set(actions), f"{key}: invalid acceptable actions")
            else:
                check(contrast and step["target"] in actions, f"{key}: expected target action and contrast")
            request = dict(role=event["role"], event=step["event"], view=view, actions=actions,
                           question=event["question"], criteria=event["actions"])
            goals = [(f"persona:{p}", motives[p]) for p in people] + list(contrast.items())
            for label, objective in goals:
                cases.append(dict(id=f"{key}/{label}", step=key, condition=label, request=request,
                                  strategy={"objective": objective}, rememberAction=scenario.get("rememberAction", False),
                                  judge={k: step[k] for k in ("target", "accept") if k in step}))
    digest(cases)
    return spec, cases


def validate_factor(cases, factor):
    check(isinstance(factor, dict) and set(factor) == {"event", "field", "value"},
          "expected event, field and value")
    matches = [c for c in cases if c["request"]["event"] == factor["event"]]
    check(matches, "factor must target a benchmark event")
    field, value = factor["field"], factor["value"]
    request = matches[0]["request"]
    if field == "priorities":
        people = {c["condition"][8:] for c in matches if c["condition"].startswith("persona:")}
        check(isinstance(value, dict) and set(value) == people and all(map(play_contract.text, value.values())),
              "provide priorities for each persona")
    elif field == "hide":
        check(play_contract.text(value) and all(value in c["request"]["view"] for c in matches),
              "fault must hide an observed field")
    elif field == "question":
        check(play_contract.text(value) and value != request[field], "expected a different question")
    elif field == "criteria":
        check(isinstance(value, dict) and set(value) == set(request["actions"])
              and all(map(play_contract.text, value.values())) and value != request[field],
              "criteria must describe the same actions")
    else:
        check(field == "rememberAction" and type(value) is bool
              and any(c["rememberAction"] != value for c in matches), "expected a history toggle")


def draw_action(actions, probabilities, seed, step):
    # Common draw for paired motives; never use the condition or evaluation label.
    draw = int(digest([seed, step])[:13], 16) / 2**52 * sum(probabilities.values())
    for action in actions:
        draw -= probabilities[action]
        if draw < 0:
            return action
    return next(a for a in reversed(actions) if probabilities[a] > 0)


PREFERENCE_PROMPT = ("Infer the player's preferred outcome for the tradeoff from their motive. "
                     "Preserve their attitude toward challenge. Return JSON priority.\n")


def intent_spec(folder, cases, strategic):
    spec = play_contract.read(folder / "intents.json")
    check(isinstance(spec, dict) and set(spec) - {"effects"} == {"tradeoff", "outcomes", "expected"}
          and play_contract.text(spec["tradeoff"]), "intents.json: expected tradeoff, outcomes and expected")
    options = spec["outcomes"]
    check(isinstance(options, list) and len(options) >= 2 and all(map(play_contract.text, options))
          and len(set(options)) == len(options), "intents.json: distinct text outcomes required")
    conditions = {c["condition"] for c in cases if c["request"]["event"] in strategic}
    expected = spec["expected"]
    check(isinstance(expected, dict) and {"low", "high"} <= expected.keys() <= conditions
          and expected["low"] != expected["high"] and all(v in options for v in expected.values()),
          "intents.json: use known conditions and distinct low/high outcomes")
    if "effects" in spec:
        mapping = spec["effects"]
        check(isinstance(mapping, dict) and set(mapping) == set(strategic), "expected strategic effects")
        for case in cases:
            req = case["request"]
            if req["event"] not in strategic:
                continue
            links = mapping[req["event"]]
            offers = req["view"].get("offers")
            check(isinstance(links, dict) and isinstance(offers, dict)
                  and set(links) == set(req["actions"]) - {"Wait"}
                  and all(isinstance(k, str) and k in offers for k in links.values())
                  and all(isinstance(o, dict) and all(type(o.get(f)) in (int, float) and math.isfinite(o[f])
                          for f in ("level", "coinsPerNormalRow", "healingRows")) for o in offers.values()),
                  "invalid offer effects")
    return spec


def preferences(cases, strategic, spec, model, rules):
    schema = obj(priority=dict(type="string", enum=spec["outcomes"]))
    plans = {}
    checks = []
    seen = set()
    for case in cases:
        req = case["request"]
        if req["event"] not in strategic:
            continue
        role, motive = req["role"], case["strategy"]["objective"]
        key = role, motive
        if key not in plans:
            data = dict(role=role, motive=motive, tradeoff=spec["tradeoff"])
            answer = model.ask(PREFERENCE_PROMPT + rules, data, schema, 64)
            validate(answer, schema)
            plans[key] = answer
        condition = case["condition"]
        if (role, condition) not in seen and condition in spec["expected"]:
            expected = spec["expected"][condition]
            actual = plans[key]["priority"]
            checks.append(dict(role=role, condition=condition, expected=expected, actual=actual,
                               matched=actual == expected))
            seen.add((role, condition))
    return plans, checks


def measure(cases, score, blind=False, aliases=None, factor=None, *, strategic=(), upper=None,
            rules="", sample=None, seed=None, planner=None, probe=None, spec=None, plans=None):
    rows = []
    history = {}
    intents = {}
    for case in cases:
        request = case["request"]
        remember = case["rememberAction"]
        strategy = {} if blind else dict(case["strategy"])
        if factor and request["event"] == factor["event"]:
            if factor["field"] == "priorities":
                if case["condition"].startswith("persona:"):
                    strategy["priority"] = factor["value"][case["condition"][8:]]
            elif factor["field"] == "hide":
                request = dict(request, view={k: v for k, v in request["view"].items() if k != factor["value"]})
            elif factor["field"] == "rememberAction":
                remember = factor["value"]
            elif factor["field"] == "criteria":
                request = dict(request, criteria={a: factor["value"][a] for a in request["actions"]})
            else:
                request = {**request, factor["field"]: factor["value"]}
        if aliases:
            mappings = aliases[request["event"]].get("values", {})
            view = {k: mappings.get(k, {}).get(v, v) if isinstance(v, str) else v
                    for k, v in request["view"].items()}
            request = dict(request, view=view)
        seat = (case["step"].split("/")[0], case["condition"], request["role"])
        if seat in history and remember:
            strategy["previousAction"] = history[seat]
        deliberate = request["event"] in strategic
        if deliberate and probe == "generated":
            strategy["intent"] = plans[request["role"], strategy["objective"]]
        elif deliberate and probe and case["condition"] in ("low", "high"):
            # Remove both the original motive and prior actions from the paired intervention.
            strategy = {"objective": "Play this round."}
            outcome = spec["expected"][case["condition"]]
            if probe in ("text", "question", "effects", "combined"):
                strategy["intent"] = outcome
            elif probe == "fields":
                strategy["intent"] = {"priority": outcome}
            if probe in ("question", "combined"):
                request = dict(request, question=f"Your priority is to {outcome}. {request['question']} Which option best serves that priority?")
            if probe in ("effects", "combined"):
                effects = spec["effects"][request["event"]]
                offers = request["view"]["offers"]
                criteria = dict(request["criteria"])
                for action, key in effects.items():
                    offer = offers[key]
                    criteria[action] += (f": difficulty {offer['level']}, coins per row {offer['coinsPerNormalRow']}, "
                                         f"healing rows {offer['healingRows']}")
                request = dict(request, criteria=criteria)
        if deliberate and planner:
            # No case, candidate, condition label or current view enters initial planning.
            key = (request["role"], strategy["objective"])
            if key not in intents:
                intents[key] = plan_intent(planner, rules, *key)
            strategy["intent"] = intents[key]
        use_upper = deliberate and upper is not None
        sampled = sample == "all" or (sample == "strategic" and deliberate)
        start = time.perf_counter()
        probs = (upper if use_upper else score)(rules, strategy, request)
        ms = 1000 * (time.perf_counter() - start)
        check(isinstance(probs, dict) and set(probs) == set(request["actions"])
              and all(type(p) in (int, float) and 0 <= p <= 1 for p in probs.values())
              and math.isclose(sum(probs.values()), 1, abs_tol=1e-5), f"{case['id']}: invalid probabilities")
        selected = (draw_action(request["actions"], probs, seed, case["step"]) if sampled
                    else max(request["actions"], key=probs.get))
        history[seat] = selected
        rows.append(dict(**case, sentView=request["view"], sentQuestion=request.get("question"),
                         sentCriteria=request.get("criteria"), sentStrategy=strategy, selected=selected,
                         scorer="upper" if use_upper else "lower", sampled=sampled,
                         probabilities=probs, ms=ms))
    return rows


def reference(kind):
    def score(rules, strategy, request):
        actions = request["actions"]
        selected = "Wait" if kind == "wait" else actions[0]
        return {action: int(action == selected) for action in actions}
    return score


def metrics(rows):
    scores = {}
    groups = defaultdict(dict)
    choices = defaultdict(Counter)
    for row in rows:
        judge = row["judge"]
        if "accept" in judge:
            scores[row["id"]] = int(row["selected"] in judge["accept"])
        else:
            groups[row["step"]][row["condition"]] = row
            if row["condition"].startswith("persona:"):
                choices[row["condition"]][row["selected"]] += 1
    effects = {}
    for key, group in groups.items():
        low, high = group["low"], group["high"]
        target = low["judge"]["target"]
        effects[key] = dict(choiceDelta=int(high["selected"] == target) - int(low["selected"] == target),
                            probabilityDelta=high["probabilities"][target] - low["probabilities"][target],
                            distinctPersonaChoices=len({r["selected"] for k, r in group.items()
                                                        if k.startswith("persona:")}))
    times = sorted(r["ms"] for r in rows)
    deltas = [e["choiceDelta"] for e in effects.values()]
    return dict(turns=len(rows), accepted=sum(scores.values()), checked=len(scores), exact=scores,
                goalEffect=statistics.mean(deltas) if deltas else None, effects=effects,
                personaChoices=dict(choices), medianMs=statistics.median(times),
                p95Ms=times[math.ceil(len(times) * 0.95) - 1])


def experiment_scores(rows, policy):
    check(isinstance(policy, dict) and set(policy) == {"hypothesis", "primary", "guardrails"}
          and play_contract.text(policy["hypothesis"]) and isinstance(policy["guardrails"], list),
          "experiment requires hypothesis, primary and guardrails")
    scores = {}
    for metric in [policy["primary"], *policy["guardrails"]]:
        check(play_contract.text(metric) and metric not in scores, "invalid or repeated metric")
        kind, _, event = metric.partition(":")
        subset = [r for r in rows if r["request"]["event"] == event]
        if kind == "accept":
            values = {r["id"]: int(r["selected"] in r["judge"]["accept"])
                      for r in subset if "accept" in r["judge"]}
        elif kind in ("contrast", "personas"):
            low, high = "low", "high"
            if kind == "personas":
                event, first, second = event.split(":")
                check(first != second, "expected distinct personas")
                low, high = "persona:" + first, "persona:" + second
                subset = [r for r in rows if r["request"]["event"] == event]
            pairs = defaultdict(dict)
            for row in subset:
                if "target" in row["judge"]:
                    pairs[row["step"]][row["condition"]] = int(row["selected"] == row["judge"]["target"])
            check(all(low in p and high in p for p in pairs.values()), "missing paired conditions")
            values = {key: pair[high] - pair[low] for key, pair in pairs.items()}
        else:
            raise ValueError(f"unknown metric: {metric}")
        check(values, f"no matching cases for {metric}")
        scores[metric] = values
    return scores


def experiments(folder, cases):
    policies = play_contract.read(folder / "experiments.json")
    check(isinstance(policies, dict) and play_contract.names(policies), "expected named experiments")
    sample = [dict(c, selected=c["request"]["actions"][0]) for c in cases]
    for policy in policies.values():
        experiment_scores(sample, policy)
    return policies


def paired_stats(scores, other):
    # Conditions and successive steps share a scenario, not independent trials.
    groups = defaultdict(list)
    for key, value in scores.items():
        groups[key.split("/")[0]].append(other[key] - value)
    deltas = {name: statistics.mean(values) for name, values in groups.items()}
    wins = sum(d > 0 for d in deltas.values())
    losses = sum(d < 0 for d in deltas.values())
    n = wins + losses
    p = None
    if n >= 2:
        tail = sum(math.comb(n, k) for k in range(min(wins, losses) + 1))
        p = min(1, 2 * tail / 2**n)
    return dict(scenarioDeltas=deltas, nonTiedScenarios=n, twoSidedSignP=p,
                meanPairedDelta=statistics.mean(deltas.values()))


def evaluate_policy(left, right, policy):
    first, second = [experiment_scores(rows, policy) for rows in (left, right)]
    results = {}
    for metric, scores in first.items():
        other = second[metric]
        check(scores.keys() == other.keys(), "unmatched metric cases")
        results[metric] = dict(before=statistics.mean(scores.values()), after=statistics.mean(other.values()),
                               paired=paired_stats(scores, other),
                               count=len(scores), lost=[k for k in scores if scores[k] > other[k]],
                               gained=[k for k in scores if scores[k] < other[k]])
    if any(item["lost"] for item in results.values()):
        return "FAIL", results
    return ("PASS" if results[policy["primary"]]["gained"] else "INCONCLUSIVE"), results


def compare(before, after):
    controls = CONTROLS
    if any(run.get("intentProbe") in controls for run in (before, after)):
        check(all(run.get("intentProbe") in controls for run in (before, after))
              and before["intentSpecHash"] == after["intentSpecHash"], "different intent controls")
    check(before["protocol"] == after["protocol"], "different benchmark inputs or game; remeasure baseline")
    for run in (before, after):
        check(digest(run["rows"]) == run["traceHash"], "corrupt benchmark trace")
    left, right = before["rows"], after["rows"]
    check(len(left) == len(right) and all(a["id"] == b["id"] and a["request"] == b["request"]
          and a["step"] == b["step"] and a["condition"] == b["condition"]
          and a["strategy"] == b["strategy"] and a["judge"] == b["judge"] for a, b in zip(left, right)),
          "unmatched observations, goals or labels")
    a, b = metrics(left), metrics(right)
    changes = {k: b["exact"][k] - v for k, v in a["exact"].items()}
    directional = {k: b["effects"][k]["choiceDelta"] - v["choiceDelta"] for k, v in a["effects"].items()}
    # A strict finite-suite gate, not a statistical claim about unseen players.
    losses = [k for k, d in changes.items() if d < 0]
    gains = [k for k, d in changes.items() if d > 0]
    primary = list((directional or changes).values())
    verdict = "INCONCLUSIVE"
    if losses or any(d < 0 for d in primary):
        verdict = "FAIL"
    elif any(d > 0 for d in primary):
        verdict = "PASS"
    policy = before.get("experiment")
    check(policy == after.get("experiment"), "different experiment plans; remeasure baseline")
    details = None
    if policy is not None:
        verdict, details = evaluate_policy(left, right, policy)
    return dict(verdict=verdict, experiment=policy, measurements=details,
                gained=gains, lost=losses, pairedEffectChanges=directional,
                acceptedBefore=a["accepted"], acceptedAfter=b["accepted"], checked=a["checked"],
                targetProbabilityChanges={k: b["effects"][k]["probabilityDelta"] - v["probabilityDelta"]
                                          for k, v in a["effects"].items()},
                changedChoices=sum(x["selected"] != y["selected"] for x, y in zip(left, right)),
                p95DeltaMs=b["p95Ms"] - a["p95Ms"])


def harness(cases):
    # Evaluator-only positive control; the model transport never receives the oracle.
    good = []
    for case in cases:
        judge, actions = case["judge"], case["request"]["actions"]
        if "accept" in judge:
            pick = judge["accept"][0]
        else:
            target = judge["target"]
            pick = target if case["condition"] == "high" else next(a for a in actions if a != target)
        good.append(dict(**case, selected=pick, probabilities={a: int(a == pick) for a in actions}, ms=0))
    control = dict(protocol="control", rows=good, traceHash=digest(good))
    checks = {}
    for kind in ("first", "wait"):
        if kind == "wait" and not all("Wait" in c["request"]["actions"] for c in cases):
            continue
        rows = measure(cases, reference(kind))
        checks[kind] = compare(control, dict(protocol="control", rows=rows, traceHash=digest(rows)))["verdict"]
    check("FAIL" in checks.values(), "suite cannot detect a constant-policy regression")
    check(compare(control, control)["verdict"] == "INCONCLUSIVE", "identical traces counted as improvement")
    return dict(status="PASS", detectedRegressions=checks)


def run(folder, spec, cases, args):
    if args.order_seed is not None:
        # Stable permutations within an event, shared across all paired goals.
        cases = [dict(c, request=dict(c["request"], actions=sorted(
            c["request"]["actions"], key=lambda a: digest([args.order_seed, c["request"]["event"], a]))))
                 for c in cases]
        for c in cases:
            req = c["request"]
            req["criteria"] = {a: req["criteria"][a] for a in req["actions"]}
    paths = [folder / name for name in ("benchmark.json", "decision.json", "config.json", "motives.json",
                                        "agent.luau", "agent.txt")]
    paths += [folder / name for name in play_contract.read(folder / "config.json")["sources"]]
    hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    protocol = digest([hashes, cases])
    if args.order_seed is not None:
        protocol = digest([protocol, args.order_seed])
    policy = None
    if args.experiment:
        policy = experiments(folder, cases)[args.experiment]
        protocol = digest([protocol, args.experiment, policy])
    factor = None
    strategic = []
    upper = None
    upper_model = None
    rules = ""
    planner = None
    probe = args.intent_probe
    definition = plans = checks = None
    persona_choice = getattr(args, "persona_choice", False)
    if persona_choice or args.split_decisions or args.intent_memory or probe or args.sample == "strategic":
        strategic = play_contract.strategic_events(folder, play_contract.read(folder / "config.json")["roles"])
        check(any(c["request"]["event"] in strategic for c in cases), "no strategic benchmark cases")
    if probe:
        definition = intent_spec(folder, cases, strategic)
        check(probe not in ("effects", "combined") or "effects" in definition, "missing intent effects")
    if persona_choice or args.split_decisions or args.intent_memory or probe == "generated":
        local = LocalModel(args.port, "local")
        upper_model = local.describe()
        rules = (folder / "agent.txt").read_text(encoding="utf-8")
    if args.intent_memory:
        planner = local
    if probe == "generated":
        plans, checks = preferences(cases, strategic, definition, local, rules)
    if persona_choice:
        def upper(rules, strategy, request):
            return persona_scores(local, rules, strategy["objective"], request)
    elif args.split_decisions:
        def upper(rules, strategy, request):
            return play_choice.classify(args.port, rules, strategy, request)
    if args.factor:
        factors = play_contract.read(folder / "factors.json")
        check(args.factor in factors, "unknown factor")
        factor = factors[args.factor]
        validate_factor(cases, factor)
    if args.reference in ("first", "wait"):
        rows = measure(cases, reference(args.reference))
        model = None
    else:
        bundle = args.decider or Path("build/deciders/d3-lite")
        meta = play_contract.read(bundle / "model.verify.json")
        check(meta.get("verified") is True, "trusted verified bundle required")
        model = dict(bundle=bundle.name, repo=meta["repo"], revision=meta["revision"])
        env = bundle.parent / "d3" if bundle.name.startswith("d3-") else bundle
        with closing(play_nanojev.ChoiceProcess(env, play_decider.__file__, bundle / "model")) as process:
            aliases = play_contract.load(folder, play_contract.read(folder / "config.json")["roles"]) if args.aliases else None
            rows = measure(cases, process.score, blind=args.reference == "blind", aliases=aliases, factor=factor,
                           strategic=strategic, upper=upper, rules=rules, sample=args.sample, seed=args.draw_seed,
                           planner=planner, probe=probe, spec=definition, plans=plans)
    code = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
            for p in map(Path, (__file__, play_agent.__file__, play_nanojev.__file__, play_decider.__file__, play_choice.__file__))}
    return dict(version=1, protocol=protocol, hashes=hashes, code=code,
                personaChoice=persona_choice, intentMemory=args.intent_memory, intentProbe=probe, intentChecks=checks,
                intentSpecHash=digest([definition, strategic]) if probe else None,
                intentPromptHash=digest(PREFERENCE_PROMPT) if plans else digest(INTENT_PROMPT) if planner else None,
                experimentName=args.experiment, experiment=policy, orderSeed=args.order_seed,
                upperModel=upper_model, strategicEvents=strategic, sample=args.sample, drawSeed=args.draw_seed,
                hypothesis=policy["hypothesis"] if policy else spec["hypothesis"],
                factorName=args.factor, factor=factor,
                split=spec["split"], model=model, reference=args.reference, aliases=args.aliases, metrics=metrics(rows),
                traceHash=digest(rows), rows=rows)


def main(argv):
    parser = argparse.ArgumentParser(prog=f"playtest {argv[0]}")
    parser.add_argument("game")
    mode = argv[0]
    if mode in ("bench", "compare"):
        parser.add_argument("run")
    if mode == "compare":
        parser.add_argument("--baseline", required=True)
        parser.add_argument("--save", action="store_true")
    if mode == "bench":
        parser.add_argument("--experiment")
        parser.add_argument("--order-seed", type=int)
        variant = parser.add_mutually_exclusive_group()
        variant.add_argument("--aliases", action="store_true")
        variant.add_argument("--reference", choices=REFERENCES)
        variant.add_argument("--factor")
        variant.add_argument("--persona-choice", action="store_true")
        variant.add_argument("--split-decisions", action="store_true")
        variant.add_argument("--intent-memory", action="store_true")
        variant.add_argument("--intent-probe", choices=CONTROLS + ("generated",))
        variant.add_argument("--sample", choices=("all", "strategic"))
        parser.add_argument("--draw-seed", type=int)
        parser.add_argument("--port", type=int, default=18087)
        parser.add_argument("--decider", type=Path)
    args = parser.parse_args(argv[1:])
    if not play_contract.names([getattr(args, k, "none") for k in ("game", "run", "baseline")]):
        parser.error("use simple game and run names")
    root = Path("captures/playtest") / args.game
    folder = Path("games") / args.game / "playtest"
    try:
        if mode == "compare":
            before, after = [play_contract.read(root / name / "benchmark.json")
                             for name in (args.baseline, args.run)]
            result = compare(before, after)
            result.update(baseline=args.baseline, candidate=args.run, protocol=before["protocol"],
                          baselineTrace=before["traceHash"], candidateTrace=after["traceHash"])
            if args.save:
                report = root / args.run / f"vs-{args.baseline}.json"
                with report.open("x", encoding="utf-8") as stream:
                    json.dump(result, stream, allow_nan=False, indent=2)
            print(json.dumps(result, indent=2))
            if result["verdict"] == "FAIL":
                raise SystemExit(1)
            return
        spec, cases = suite(folder)
        if mode == "bench-doctor":
            if (folder / "intents.json").exists():
                roles = play_contract.read(folder / "config.json")["roles"]
                intent_spec(folder, cases, play_contract.strategic_events(folder, roles))
            if (folder / "experiments.json").exists():
                experiments(folder, cases)
            if (folder / "factors.json").exists():
                factors = play_contract.read(folder / "factors.json")
                check(isinstance(factors, dict) and play_contract.names(factors), "expected named factors")
                for factor in factors.values():
                    validate_factor(cases, factor)
            print(f"{len(cases)} development cases: {digest(cases)}")
            return
        if mode == "evaluate-harness":
            print(json.dumps(harness(cases)))
            return
        if bool(args.sample) != (args.draw_seed is not None):
            parser.error("--sample and --draw-seed must be used together")
        if args.decider and args.reference in ("first", "wait"):
            parser.error("constant references do not use a model or aliases")
        out = root / args.run
        check(not out.exists(), "choose a new run name")
        result = run(folder, spec, cases, args)
        out.mkdir(parents=True)
        with (out / "benchmark.json").open("x", encoding="utf-8") as stream:
            json.dump(result, stream, ensure_ascii=False, allow_nan=False, indent=2)
        print(out, json.dumps({k: v for k, v in result["metrics"].items() if k != "exact"}))
    except (ValueError, KeyError, OSError, TypeError) as exc:
        parser.error(str(exc))
