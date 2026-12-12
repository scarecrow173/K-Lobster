import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync } from "node:fs";
import { basename, join, resolve } from "node:path";

let project = resolve("build");
function verify() {
  const build = project;
  mkdirSync(build, { recursive: true });
  project = mkdtempSync(join(build, "assets-debug-"));
  copyFileSync("asphalt.toml", join(project, "asphalt.toml"));
  cpSync("assets", join(project, "assets"), { recursive: true });
  // Pipeline probes are fixtures, not game content: overlay them onto the
  // isolated asset tree so the production input globs are exercised verbatim.
  cpSync("scripts/fixtures/assets", join(project, "assets"), { recursive: true });
  for (const game of readdirSync("games", { withFileTypes: true })) {
    if (!game.isDirectory()) continue;
    const gameAssets = join("games", game.name, "assets");
    if (existsSync(gameAssets)) cpSync(gameAssets, join(project, gameAssets), { recursive: true });
  }

  function sync(target, env = process.env) {
    const result = spawnSync("asphalt", ["sync", target], { cwd: project, env, stdio: "inherit" });
    if (result.error) throw result.error;
    assert.equal(result.status, 0, `Asphalt ${target} sync failed`);
  }

  sync("debug");
  const pngSignature = Buffer.from("89504e470d0a1a0a", "hex");
  // Debug preserves the source filename, even after converting SVG bytes to PNG.
  const debugImage = readFileSync(join(project, ".asphalt-debug", "sandbox_marker.svg"));
  assert.deepEqual(debugImage.subarray(0, 8), pngSignature, "debug output must contain PNG data");

  // With no Cloud IDs, only the Studio backend can generate usable local references.
  // roblox_install resolves this override without starting or touching Roblox Studio.
  const studio = join(project, "studio");
  const content = process.platform === "darwin"
    ? join(studio, "Contents", "Resources", "content")
    : join(studio, "content");
  mkdirSync(content, { recursive: true });
  sync("studio", { ...process.env, ROBLOX_STUDIO_PATH: studio });

  const generated = join(project, "games/sandbox/src/shared/generated");
  const uiModule = readFileSync(join(generated, "UiAssets.luau"), "utf8");
  const imageFolder = `.asphalt-${basename(project).toLowerCase()}`;
  const markerReference = uiModule.match(/\["sandbox_marker\.svg"\] = "rbxasset:\/\/([^"/]+)\/([^"/]+\.png)"/);
  assert.ok(markerReference, "missing generated reference for sandbox_marker.svg");
  assert.equal(markerReference[1], imageFolder);
  const marker = readFileSync(join(content, imageFolder, markerReference[2]));
  assert.ok(marker.equals(debugImage), "the generated reference must point to the converted PNG");
  console.log(`Verified PNG conversion and Luau code generation in ${project}`);
}
try {
  verify();
} catch (error) {
  console.error(`[ASPHALT_DEBUG] ${project}\n  Reason : ${error.message}\n  Expect : PNG and matching Studio reference\n  Fix    : Check scripts/fixtures/assets/ui/sandbox_marker.svg and the UiAssets input, then rerun mise run assets:debug.`);
  process.exitCode = 1;
}
