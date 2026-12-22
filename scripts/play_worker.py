"""File mailbox transport for independent Worker decision processes."""
import argparse
import json
import sys
import time
import uuid
from pathlib import Path


def publish(path, data):
    temp = path.with_suffix("." + uuid.uuid4().hex + ".tmp")
    temp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    for attempt in range(8):
        try:
            temp.replace(path)
            return
        except PermissionError:
            if attempt == 7:
                raise
            time.sleep(0.025 * (attempt + 1))


def wait(path, timeout=600, *, cancelled=None):
    deadline = time.monotonic() + timeout
    while not path.is_file():
        if cancelled is not None and cancelled.is_set():
            return None
        if time.monotonic() >= deadline:
            raise TimeoutError(str(path))
        time.sleep(0.1)
    return json.loads(path.read_text(encoding="utf-8"))


class Mailbox:
    def __init__(self, path):
        self.path = path
        self.previous = None
        path.mkdir(parents=True, exist_ok=True)

    def notify(self, question):
        publish(self.path / "question.json", question)
        if self.previous:
            publish(self.path / (self.previous + ".next"), question)
        self.previous = question.get("id")

    def ask(self, system, data, schema, limit, temperature=0, *, cancelled=None):
        token = uuid.uuid4().hex
        self.notify(dict(id=token, system=system, data=data, schema=schema))
        return wait(self.path / (token + ".json"), cancelled=cancelled)

    def close(self, failed=False):
        self.notify(dict(done=not failed, failed=failed))

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.close(failed=exc_type is not None)


def next_question(path, token=None, answer=None, timeout=600):
    question = wait(path / "question.json", timeout)
    if token is None:
        return question
    if not token or question.get("id") != token:
        raise ValueError("stale question")
    (path / (token + ".claim")).mkdir()
    publish(path / (token + ".json"), answer)
    return wait(path / (token + ".next"), timeout)


def read_answer(source):
    if source.startswith("@"):
        return json.loads(Path(source[1:]).read_text(encoding="utf-8"))
    return json.loads(source)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("path", type=Path)
    parser.add_argument("extra", nargs="*")
    args = parser.parse_args()
    if not args.extra:
        result = next_question(args.path)
    elif len(args.extra) == 2:
        token, source = args.extra
        result = next_question(args.path, token, read_answer(source))
    elif len(args.extra) == 3:
        token, action, intent = args.extra
        result = next_question(args.path, token, dict(action=action, intent=intent))
    else:
        parser.error("use PATH, PATH TOKEN JSON, or PATH TOKEN ACTION INTENT")
    if args.extra and 'current' in result.get('data', {}) and 'action' in result['schema'].get('properties', {}):
        # The same Worker retains the rules and persona across turns.
        result = dict(id=result['id'], current=result['data']['current'])
    sys.stdout.reconfigure(encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    if result.get("failed"):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
