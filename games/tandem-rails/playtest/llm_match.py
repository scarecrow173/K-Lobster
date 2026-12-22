"""Record direct-model decisions; seat_protocol owns decision opportunities and input timing."""
import argparse
import asyncio
import collections
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from direct_model import LocalLLM, ask_all
from seat_protocol import SeatTracker, check_view, input_chain

ROOT = Path(__file__).resolve().parents[3]
BRIDGE = Path(__file__).with_name("llm_round_bridge.luau")
DT = 1 / 30
OPPONENTS = ["CPU", "Attacker", "Chaser", "Director", "HybridCat"]
ROLES = ("Front", "Rear", "Cat")
# Fixed offline reactions matching the previous spectator contract. The cue
# delay equals the reaction so signal and hazard decisions share one budget.
REACTION = {"Front": 0.22, "Rear": 0.24, "Cat": 0.20}
CAT_INTERVAL = 3.0
PLAYERS = {role: {"reaction": seconds, "cue": seconds} for role, seconds in REACTION.items()}


def dump_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(path.suffix + ".tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False), encoding="utf-8")
    temp.replace(path)


def append_jsonl(fileobj, data):
    fileobj.write(json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False) + "\n")
    fileobj.flush()


def finite(value, digits=3):
    if value is None:
        return None
    return round(float(value), digits)


class Bridge:
    def __init__(self):
        command = ["lune", "run", str(BRIDGE)]
        if shutil.which("lune") is None:
            command = ["mise", "exec", "--", *command]
        self.process = subprocess.Popen(
            command,
            cwd=ROOT,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            bufsize=1,
        )

    def call(self, **command):
        if self.process.poll() is not None:
            raise RuntimeError("lune bridge exited: " + self.process.stderr.read())
        self.process.stdin.write(json.dumps(command, separators=(",", ":")) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("lune bridge closed stdout: " + self.process.stderr.read())
        response = json.loads(line)
        if not response.get("ok"):
            raise RuntimeError(response.get("error", "unknown bridge error"))
        return response["state"]

    def close(self):
        if self.process.poll() is None:
            try:
                self.process.stdin.close()
                self.process.wait(timeout=2)
            except Exception:
                self.process.kill()
        if self.process.poll() is None:
            self.process.kill()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


def tick_time(tick):
    return round(tick * DT, 8)


class MatchRunner:
    def __init__(self, model, mode, opponent, evidence_dir):
        self.model = model
        self.mode = mode
        self.opponent = opponent
        self.evidence_dir = evidence_dir
        self.decision_path = evidence_dir / f"decisions-{opponent}.jsonl"
        self.decision_file = self.decision_path.open("w", encoding="utf-8", newline="\n")
        self.input_sequence = 0
        self.question_serial = 0
        self.trackers = {role: SeatTracker(role, check_view) for role in ROLES}
        self.pending = []
        self.recording = []
        self.llm_calls = 0
        self.prompt_tokens = 0
        self.completion_tokens = 0
        self.inference_seconds = 0.0
        self.hits = 0
        self.heals = 0
        self.cat_accepted = 0
        self.cat_rejected = 0
        self.cat_decision_counts = collections.Counter()
        self.seat_decision_counts = collections.Counter()

    def close(self):
        self.decision_file.close()

    def events(self, packet):
        found = []
        for role in ROLES:
            seat_state = packet[role]
            tracker = self.trackers[role]
            for request, kind, *extra in tracker.poll(seat_state, seat_state["elapsed"], PLAYERS, 0):
                if role == "Cat" and self.opponent == "CPU":
                    # An inert CPU cat has no decisions; asking the model to Wait is noise.
                    continue
                self.question_serial += 1
                found.append({
                    "id": f"q{self.question_serial}",
                    "seat": role,
                    "event": request["event"],
                    "actions": list(request["actions"]),
                    "view": request["view"],
                    "opportunity": {"kind": request["event"], "prompt": request["question"]},
                    "request": request,
                    "lane": seat_state.get("lane") or 0,
                })
        return found

    def decide(self, bridge, state, questions):
        answers = asyncio.run(ask_all(self.model, questions))
        for question, answer in zip(questions, answers, strict=True):
            self.llm_calls += 1
            usage = answer.get("usage") or {}
            self.prompt_tokens += int(usage.get("prompt_tokens") or 0)
            self.completion_tokens += int(usage.get("completion_tokens") or 0)
            self.inference_seconds += float(answer.get("inferenceSeconds") or 0)
            self.seat_decision_counts[question["seat"]] += 1
            if question["seat"] == "Cat":
                self.cat_decision_counts[answer["action"]] += 1
            request = question["request"]
            decided_at = request["view"]["elapsed"]
            chain = input_chain(request, answer["action"], question["lane"])
            scheduled = []
            for delay, primitive in chain:
                self.input_sequence += 1
                item = {
                    "at": decided_at + delay,
                    "seat": question["seat"],
                    "action": primitive,
                    "tick": round((decided_at + delay) / DT),
                    "sequence": self.input_sequence,
                    "decision": question["id"],
                }
                self.pending.append(item)
                scheduled.append(item)
            self.pending.sort(key=lambda item: (item["tick"], item["sequence"]))
            public_view = dict(request["view"], opportunity=question["opportunity"])
            append_jsonl(self.decision_file, {
                "id": question["id"],
                "opponent": self.opponent,
                "at": finite(state["elapsed"]),
                "seat": question["seat"],
                "event": question["event"],
                "publicView": public_view,
                "availableActions": question["actions"],
                "assessment": answer["assessment"],
                "action": answer["action"],
                "intent": answer["intent"],
                "scheduledInputs": [
                    {"tick": item["tick"], "at": tick_time(item["tick"]), "seat": item["seat"], "action": item["action"]}
                    for item in scheduled
                ],
                "rawModelContent": answer["raw"],
                "inferenceSeconds": answer["inferenceSeconds"],
                "usage": answer.get("usage"),
                "systemFingerprint": answer.get("systemFingerprint"),
            })

    def apply_due(self, bridge, state):
        current_tick = int(round(state["elapsed"] / DT))
        while self.pending and self.pending[0]["tick"] <= current_tick:
            item = self.pending.pop(0)
            before_cat = dict(state.get("cat") or {})
            before_attack = (state.get("attackIndex"), state.get("attackKind"), state.get("attackResolved"))
            if item["seat"] == "Cat":
                state = bridge.call(op="catInput", action=item["action"])
            else:
                state = bridge.call(op="input", seat=item["seat"], action=item["action"])
            applied_at = state["elapsed"]
            accepted = True
            if item["seat"] == "Cat":
                after_cat = dict(state.get("cat") or {})
                after_attack = (state.get("attackIndex"), state.get("attackKind"), state.get("attackResolved"))
                accepted = before_cat != after_cat or before_attack != after_attack
                if accepted:
                    self.cat_accepted += 1
                else:
                    self.cat_rejected += 1
            entry = {
                # Keep the exact simulated application time. Rounding this value to
                # a display tick can move a trap or attack across a frame boundary.
                "at": float(applied_at),
                "tick": item["tick"],
                "seat": item["seat"],
                "action": item["action"],
                "decision": item["decision"],
                "appliedAt": float(applied_at),
            }
            if item["seat"] == "Cat":
                entry["accepted"] = accepted
            self.recording.append(entry)
            append_jsonl(self.decision_file, {"inputApplied": entry, "opponent": self.opponent})
        return state

    def play(self):
        with Bridge() as bridge:
            state = bridge.call(op="new", mode=self.mode, opponent=self.opponent)
            if not state.get("contract", {}).get("hasCatInput") or not state.get("contract", {}).get("hasOpponent"):
                raise RuntimeError("Round does not expose the required opponent/cat contract")
            timing = {"catInterval": CAT_INTERVAL, "reaction": dict(REACTION)}
            previous_lives = state["lives"]
            guard = 0
            while state["status"] == "Running" and guard < 2400:
                guard += 1
                state = self.apply_due(bridge, state)
                packet = bridge.call(op="seats")["seats"]
                questions = self.events(packet)
                if questions:
                    self.decide(bridge, state, questions)
                state = bridge.call(op="step", dt=DT)
                if state["lives"] < previous_lives:
                    self.hits += previous_lives - state["lives"]
                elif state["lives"] > previous_lives:
                    self.heals += state["lives"] - previous_lives
                previous_lives = state["lives"]
            if state["status"] == "Running":
                raise RuntimeError("round exceeded the expected simulation tick budget")
            return {
                "opponent": self.opponent,
                "mode": self.mode,
                "status": state["status"],
                "finishReason": state.get("finishReason", ""),
                "elapsed": finite(state["elapsed"]),
                "lives": state["lives"],
                "coins": state["coins"],
                "score": state["score"],
                "combo": state["combo"],
                "bonusScore": state["bonusScore"],
                "hits": self.hits,
                "heals": self.heals,
                "timing": timing,
                "recording": self.recording,
                "inputCount": len(self.recording),
                "catInputs": sum(1 for item in self.recording if item["seat"] == "Cat"),
                "catActionCounts": dict(sorted(collections.Counter(item["action"] for item in self.recording if item["seat"] == "Cat").items())),
                "catDecisionCounts": dict(sorted(self.cat_decision_counts.items())),
                "seatDecisionCounts": dict(sorted(self.seat_decision_counts.items())),
                "catAccepted": self.cat_accepted,
                "catRejected": self.cat_rejected,
                "llmCalls": self.llm_calls,
                "promptTokens": self.prompt_tokens,
                "completionTokens": self.completion_tokens,
                "inferenceSeconds": round(self.inference_seconds, 3),
                "decisionLog": str(self.decision_path.as_posix()),
            }


def lua_quote(value):
    return json.dumps(str(value), ensure_ascii=False)


def lua_value(value, indent=0):
    pad = "\t" * indent
    if isinstance(value, dict):
        parts = ["{"]
        for key, child in value.items():
            parts.append(f"{pad}\t{key} = {lua_value(child, indent + 1)},")
        parts.append(pad + "}")
        return "\n".join(parts)
    if isinstance(value, list):
        parts = ["{"]
        for child in value:
            parts.append(f"{pad}\t{lua_value(child, indent + 1)},")
        parts.append(pad + "}")
        return "\n".join(parts)
    if isinstance(value, str):
        return lua_quote(value)
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return "nil"
    return repr(value)


def recording_module(result, model_props, evidence_path):
    inputs = []
    for item in result["recording"]:
        inputs.append({"at": item["at"], "seat": item["seat"], "action": item["action"]})
    data = {
        "version": 1,
        "mode": result["mode"],
        "opponent": result["opponent"],
        "dt": DT,
        "generatedBy": "games/tandem-rails/playtest/llm_match.py",
        "model": Path(model_props.get("model_path", "local")).name,
        "decisionLog": str(evidence_path.as_posix()),
        "inputs": inputs,
        "result": {
            "status": result["status"],
            "finishReason": result["finishReason"],
            "elapsed": result["elapsed"],
            "lives": result["lives"],
            "coins": result["coins"],
            "score": result["score"],
        },
    }
    body = lua_value(data)
    return "--!strict\n\n-- Generated by llm_match.py from real local-model decisions. Do not edit by hand.\nreturn table.freeze(" + body + ")\n"


def write_module(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(path.suffix + ".tmp")
    temp.write_text(content, encoding="utf-8", newline="\n")
    temp.replace(path)


def compare_results(results):
    best_score = max(results.values(), key=lambda item: (item["score"], item["lives"], item["coins"]))
    best_survival = max(results.values(), key=lambda item: (item["lives"], -item["hits"], item["score"]))
    return {
        "bestScoreOpponent": best_score["opponent"],
        "bestSurvivalOpponent": best_survival["opponent"],
        "rankedByScore": [
            {"opponent": item["opponent"], "score": item["score"], "lives": item["lives"], "coins": item["coins"], "status": item["status"]}
            for item in sorted(results.values(), key=lambda x: (x["score"], x["lives"], x["coins"]), reverse=True)
        ],
    }


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["Classic", "Routes", "Purpose", "Difficulty", "Hybrid"], default="Hybrid")
    parser.add_argument("--opponents", default=",".join(OPPONENTS))
    parser.add_argument("--port", type=int, default=int(os.environ.get("KL_LLM_PORT", "18087")))
    parser.add_argument("--model", default="local")
    parser.add_argument("--evidence-dir", required=True, help="New or empty run directory")
    parser.add_argument("--recording-module", help="New replay file (default: replay.luau in run directory)")
    parser.add_argument("--select-opponent", default="HybridCat")
    args = parser.parse_args(argv)

    evidence_dir = Path(args.evidence_dir)
    if evidence_dir.exists() and any(evidence_dir.iterdir()):
        parser.error("use an empty evidence directory to preserve previous decisions")
    if not args.recording_module:
        args.recording_module = str(evidence_dir / "replay.luau")
    if Path(args.recording_module).exists():
        parser.error("recording already exists; choose a new path")
    evidence_dir.mkdir(parents=True, exist_ok=True)
    opponents = [item.strip() for item in args.opponents.split(",") if item.strip()]
    invalid = sorted(set(opponents) - set(OPPONENTS))
    if not opponents or len(set(opponents)) != len(opponents):
        parser.error("choose one or more distinct opponents")
    if invalid:
        raise SystemExit(f"unknown opponents: {invalid}")
    model = LocalLLM(args.port, args.model)
    model_evidence = {
        "port": args.port,
        "model": args.model,
        "modelPath": model.props.get("model_path"),
        "modelFtype": model.props.get("model_ftype"),
        "context": model.props.get("n_ctx"),
        "startedAt": datetime.now(timezone.utc).isoformat(),
    }
    dump_json(evidence_dir / "model-server.json", model_evidence)

    results = {}
    for opponent in opponents:
        print(f"[llm-match] running {opponent}", flush=True)
        runner = MatchRunner(model, args.mode, opponent, evidence_dir)
        try:
            result = runner.play()
        finally:
            runner.close()
        results[opponent] = result
        dump_json(evidence_dir / f"inputs-{opponent}.json", {
            "mode": result["mode"],
            "opponent": opponent,
            "dt": DT,
            "inputs": result["recording"],
            "result": {key: result[key] for key in ("status", "finishReason", "elapsed", "lives", "coins", "score")},
        })
        print(
            f"[llm-match] {opponent}: {result['status']} score={result['score']} "
            f"lives={result['lives']} inputs={result['inputCount']} llmCalls={result['llmCalls']}",
            flush=True,
        )

    comparison = compare_results(results) if results else {}
    selected_name = args.select_opponent if args.select_opponent in results else next(iter(results))
    selected = results[selected_name]
    module_content = recording_module(selected, model.props, Path(selected["decisionLog"]))
    write_module(Path(args.recording_module), module_content)

    report = {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "mode": args.mode,
        "dt": DT,
        "catDecisionIntervalSeconds": selected["timing"]["catInterval"],
        "reactionSeconds": selected["timing"]["reaction"],
        "model": model_evidence,
        "opponents": results,
        "comparison": comparison,
        "recordingModule": str(Path(args.recording_module).as_posix()),
        "recordingOpponent": selected_name,
        "recordingInputCount": len(selected["recording"]),
        "seatDecisionCounts": {name: results[name]["seatDecisionCounts"] for name in results},
        "evidenceFiles": {
            "modelServer": str((evidence_dir / "model-server.json").as_posix()),
            "decisionLogs": {name: results[name]["decisionLog"] for name in results},
            "inputRecordings": {name: str((evidence_dir / f"inputs-{name}.json").as_posix()) for name in results},
        },
    }
    dump_json(evidence_dir / "opponent-comparison.json", report)
    print(json.dumps({
        "recordingModule": report["recordingModule"],
        "recordingOpponent": selected_name,
        "comparison": comparison,
        "results": {
            name: {key: result[key] for key in ("status", "score", "lives", "coins", "hits", "inputCount", "catInputs", "llmCalls")}
            for name, result in results.items()
        },
    }, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
