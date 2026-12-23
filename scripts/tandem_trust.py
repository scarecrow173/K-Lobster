"""Hold one junction fixed and intervene only on public advice and remembered trust."""
import json
from pathlib import Path

import play_agent
import play_bench
from play_experience import STATE_FIELDS


def probe(model, folder):
    _, cases = play_bench.suite(folder)
    rules = (folder / "agent.txt").read_text(encoding="utf8")
    for case in cases:
        if case["step"] != "partner-risk/0" or not case["condition"].startswith("persona:"):
            continue
        req = case["request"]
        for advice in ("", "Risk", "Recover"):
            request = dict(req, view=dict(req["view"], preference=advice))
            for trust in ("", "My partner's advice has been reliable.", "My partner's advice has been unreliable."):
                memory = dict(dict.fromkeys(STATE_FIELDS, ""), episodes=[], partnerTrust=trust)
                scores = play_agent.persona_scores(model, rules, case["strategy"]["objective"], request, memory)
                yield dict(persona=case["condition"], advice=advice, trust=trust, action=max(scores, key=scores.get))


if __name__ == "__main__":
    model = play_agent.LocalModel(18087, "local")
    for row in probe(model, Path("games/tandem-rails/playtest")):
        print(json.dumps(row), flush=True)
