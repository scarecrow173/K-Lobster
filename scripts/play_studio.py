# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""Game-agnostic local Roblox Studio MCP command transport."""
import argparse
import asyncio
import base64
import json
import os
import sys
import time
import uuid
from contextlib import asynccontextmanager
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

REQUIRED_TOOLS = {"list_roblox_studios", "get_studio_state", "execute_luau", "screen_capture"}


@asynccontextmanager
async def connect():
    root = Path(os.environ["LOCALAPPDATA"]) / "Roblox"
    bat = root / "mcp.bat"
    if not bat.exists():
        raise RuntimeError(f"{bat} not found; check the Roblox Studio installation and MCP server setup")
    params = StdioServerParameters(
        command="cmd.exe",
        args=["/d", "/c", "mcp.bat"],
        cwd=str(root),
        env=dict(os.environ),
    )
    async with stdio_client(params) as streams, ClientSession(*streams) as session:
        await session.initialize()
        names = {tool.name for tool in (await session.list_tools()).tools}
        missing = REQUIRED_TOOLS - names
        if missing:
            raise RuntimeError(f"MCP server lacks required tools {sorted(missing)}")

        async def call(tool, **args):
            result = await session.call_tool(tool, args)
            if result.isError:
                raise RuntimeError(str(result.content[0].text))
            if tool == "screen_capture":
                return base64.b64decode(next(x.data for x in result.content if x.type == "image"))
            return result.content[0].text

        deadline = time.monotonic() + 10
        last_error = "no studios reported yet"
        while True:
            try:
                payload = json.loads(await call("list_roblox_studios"))
                if payload.get("studios"):
                    break
            except (AttributeError, IndexError, json.JSONDecodeError, RuntimeError) as exc:
                last_error = str(exc)
            if time.monotonic() >= deadline:
                raise RuntimeError(f"no Roblox Studio instances became visible within 10 seconds: {last_error}")
            await asyncio.sleep(0.5)
        yield call


def load_studios(listing_text: str) -> list[dict]:
    payload = json.loads(listing_text)
    studios = payload.get("studios")
    if not isinstance(studios, list):
        raise RuntimeError(f"unexpected studio listing: {listing_text[:160]!r}")
    return studios


async def command_list() -> None:
    async with connect() as call:
        print(await call("list_roblox_studios"))


async def command_start(edit_id: str, game: str, count: int) -> None:
    if count < 1 or count > 8:
        raise RuntimeError("COUNT must be a positive integer no greater than 8")
    target = f"{game}.rbxl"
    async with connect() as call:
        studios = load_studios(await call("list_roblox_studios"))
        matches = [s for s in studios if Path(s.get("file") or s.get("name") or "").name == target]
        if len(matches) != 1:
            ids = [s.get("id") for s in matches]
            raise RuntimeError(f"expected exactly one open {target}; found {len(matches)} (ids {ids})")
        studio = matches[0]
        if studio.get("id") != edit_id:
            raise RuntimeError(f"unique {target} Edit instance id is {studio.get('id')}, not {edit_id}")
        state = await call("get_studio_state", studio_id=edit_id)
        if "Current Studio Mode: Edit" not in state or "Available DataModels: Edit" not in state:
            raise RuntimeError(f"{edit_id} is not a usable Edit instance: {state}")
        code = (
            'task.spawn(function() print(game:GetService("StudioTestService"):ExecuteMultiplayerTestAsync('
            f"{count}, \"KL-play\"))"
            ' end); return "requested"'
        )
        print(await call("execute_luau", studio_id=edit_id, datamodel_type="Edit", code=code))


async def command_capture(studio_id: str, output: str) -> None:
    async with connect() as call:
        data = await call("screen_capture", studio_id=studio_id, capture_id=f"KL-capture-{uuid.uuid4().hex}")
        if not isinstance(data, bytes):
            raise RuntimeError("screen_capture did not return image bytes")
        path = Path(output)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        print(path)


async def command_exec(studio_id: str, datamodel_type: str, lua_path: str) -> None:
    code = Path(lua_path).read_text(encoding="utf-8")
    async with connect() as call:
        print(await call("execute_luau", studio_id=studio_id, datamodel_type=datamodel_type, code=code))


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Drive local Roblox Studio through its bundled MCP server.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("list", help="print the raw list_roblox_studios JSON")

    start = subparsers.add_parser("start", help="start a multiplayer test from a unique Edit place")
    start.add_argument("edit_id")
    start.add_argument("game")
    start.add_argument("count", type=int)

    capture = subparsers.add_parser("capture", help="capture a Studio screen to a file")
    capture.add_argument("id")
    capture.add_argument("path")

    execute = subparsers.add_parser("exec", help="execute a UTF-8 Luau file in a Studio datamodel")
    execute.add_argument("id")
    execute.add_argument("datamodel_type", choices=["Edit", "Client", "Server"])
    execute.add_argument("path")
    return parser.parse_args()


async def async_main() -> None:
    args = parse_args()
    if args.command == "list":
        await command_list()
    elif args.command == "start":
        await command_start(args.edit_id, args.game, args.count)
    elif args.command == "capture":
        await command_capture(args.id, args.path)
    elif args.command == "exec":
        await command_exec(args.id, args.datamodel_type, args.path)


def main() -> None:
    try:
        asyncio.run(async_main())
    except Exception as exc:
        print(f"play_studio: {exc}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
