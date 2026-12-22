"""Direct model for offline recordings."""
import asyncio
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'scripts'))
from play_agent import LocalModel, TEXT, obj
from seat_rules import RULES, assert_public_view


class LocalLLM:
    def __init__(self, port, model="local"):
        self.client = LocalModel(port, model)
        self.props = self.client.properties()

    def ask(self, system, data, actions, limit=128):
        schema = obj(assessment=TEXT, action=dict(type="string", enum=list(actions)), intent=TEXT)
        started = time.monotonic()
        answer, reply = self.client.complete(system, data, schema, limit)
        return dict(answer, raw=reply["choices"][0]["message"]["content"],
                    inferenceSeconds=round(time.monotonic() - started, 3), usage=reply.get("usage", {}),
                    systemFingerprint=reply.get("system_fingerprint", ""))


REPLY_CONTRACT = "Choose exactly one available action. Do not use hidden information."


def model_input(question):
    return {
        "availableActions": question["actions"],
        "publicView": question["view"],
        "opportunity": question["opportunity"],
        "replyContract": REPLY_CONTRACT,
    }


async def ask_one(model, question):
    assert_public_view([question["view"], question["opportunity"]], question["seat"])
    last_error = None
    for attempt in range(2):
        try:
            answer = await asyncio.to_thread(
                model.ask,
                RULES[question["seat"]] + " Return JSON with an English assessment under 12 words, then action and a very short Japanese public intent.",
                model_input(question),
                question["actions"],
            )
            if answer["action"] not in question["actions"]:
                raise RuntimeError(f"model action {answer['action']!r} is not available")
            return answer
        except Exception as exc:
            last_error = exc
            if attempt == 0:
                await asyncio.sleep(0.2)
    raise RuntimeError(f"local model could not answer {question['id']} after a retry: {last_error}") from last_error


async def ask_all(model, questions):
    return await asyncio.gather(*(ask_one(model, question) for question in questions))
