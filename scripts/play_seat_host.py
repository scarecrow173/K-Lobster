"""One stateful Luau controller per seat. The game clock stays in Studio."""
import asyncio
import json
from contextlib import asynccontextmanager


@asynccontextmanager
async def lune_seat(driver, trial, role):
    child = await asyncio.create_subprocess_exec(
        "lune", "run", str(driver), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)

    async def send(message):
        child.stdin.write((json.dumps(message, allow_nan=False) + "\n").encode())
        await child.stdin.drain()
        line = await asyncio.wait_for(child.stdout.readline(), 5)
        if not line:
            raise RuntimeError(f"{role} controller closed unexpectedly")
        return line.strip()

    async def inputs(**message):
        return json.loads(await send(message))["inputs"]

    try:
        ready = await send(dict(role=role, controller=trial["controllers"][role],
                                profile=trial["players"][role], offset=trial["offset"],
                                opponent=trial["opponent"]))
        if ready != b"ready":
            raise RuntimeError(f"{role} controller failed to initialize")
        yield inputs
    finally:
        child.stdin.close()
        try:
            await asyncio.wait_for(child.wait(), 2)
        except TimeoutError:
            child.kill()
            await child.wait()
