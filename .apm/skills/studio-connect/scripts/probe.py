# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""Read-only probe: verify a Roblox Studio place is reachable through the Studio MCP server."""
import argparse
import asyncio
import json
import os
import sys
import time
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def probe(project: str, wait: int) -> str | None:
    root = Path(os.environ["LOCALAPPDATA"]) / "Roblox"
    bat = root / "mcp.bat"
    if not bat.exists():
        return f"{bat} not found; check the Roblox Studio installation and enable the MCP server (see README.md#roblox-studio)"
    params = StdioServerParameters(
        command="cmd.exe",
        args=["/d", "/c", "mcp.bat"],
        cwd=str(root),
        env=dict(os.environ),
    )
    target = f"{project}.rbxl".lower()
    async with stdio_client(params) as streams, ClientSession(*streams) as session:
        await session.initialize()
        names = {tool.name for tool in (await session.list_tools()).tools}
        missing = {"list_roblox_studios", "get_studio_state"} - names
        if missing:
            return f"MCP server lacks tools {sorted(missing)}; check connection settings in apm.yml"

        deadline = time.monotonic() + max(wait, 2)
        last_problem = "no studios reported yet"
        while True:
            try:
                listing = await session.call_tool("list_roblox_studios", {})
            except Exception as exc:  # proxy warmup
                last_problem = f"list_roblox_studios failed: {exc}"
                studios = None
            else:
                text = listing.content[0].text if listing.content else ""
                studios = None
                try:
                    studios = json.loads(text).get("studios", [])
                except (json.JSONDecodeError, AttributeError):
                    last_problem = f"unexpected studio listing: {text[:120]!r}"
            if studios:
                matches = [
                    s for s in studios
                    if Path(s.get("file") or s.get("name") or "").name.lower() == target
                ]
                if len(matches) > 1:
                    ids = [s.get("id") for s in matches]
                    return f"multiple Studio instances have {project}.rbxl open (ids {ids}); specify which one to use instead of guessing"
                if len(matches) == 1:
                    studio = matches[0]
                    state = await session.call_tool("get_studio_state", {"studio_id": studio["id"]})
                    state_text = state.content[0].text if state.content else ""
                    if (
                        getattr(state, "isError", False)
                        or not state_text.strip()
                        or "No Roblox Studio instances are connected" in state_text
                        or "Studio Mode" not in state_text
                    ):
                        return f"get_studio_state for {studio['id']} returned no valid state: {state_text[:120]!r}"
                    print(f"{studio.get('file') or studio.get('name')} id={studio['id']} mode={studio.get('mode')}")
                    print(state_text)
                    return None
                last_problem = f"{project}.rbxl not found via MCP; check mise run studio:status before launching"
            if time.monotonic() >= deadline:
                return last_problem
            await asyncio.sleep(2)


def main() -> None:
    parser = argparse.ArgumentParser(description="Verify a project's place is open and reachable through the Studio MCP server.")
    parser.add_argument("project", help="game directory name under games/, e.g. tandem-rails")
    parser.add_argument("--wait", type=int, default=0, help="seconds to keep retrying while Studio starts")
    args = parser.parse_args()
    try:
        problem = asyncio.run(asyncio.wait_for(probe(args.project, args.wait), timeout=args.wait + 60))
    except TimeoutError:
        problem = "timed out while talking to the Studio MCP server process"
    if problem:
        print(f"probe: {problem}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
