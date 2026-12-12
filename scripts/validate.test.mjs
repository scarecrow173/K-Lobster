import { strict as assert } from "node:assert";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const validator = fileURLToPath(new URL("./validate.luau", import.meta.url));

test("phase rules apply per game and tighten shared checks", (t) => {
  const cwd = mkdtempSync(join(tmpdir(), "k-lobster-"));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));

  function write(path, content) {
    const file = join(cwd, path);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, content);
  }

  function validate(status, ...messages) {
    const result = spawnSync("lune", ["run", validator], { cwd, encoding: "utf8" });
    if (result.error) throw result.error;
    assert.equal(result.status, status, result.stdout + result.stderr);
    for (const message of messages) {
      assert.ok(result.stdout.includes(message), result.stdout);
    }
  }

  const phase = (id) => `current_phase = "${id}"\nexit_gate = "pending"\nevidence = ""\n`;
  write("games/prototype/src/main.luau", "return 1");
  validate(1, "games/prototype/phase.toml");
  write("games/prototype/phase.toml", phase("unknown"));
  validate(1, "unknown current_phase");
  write("games/prototype/phase.toml", phase("phase1_greybox").replace("pending", "approved"));
  validate(1, "provide evidence");
  write("games/prototype/phase.toml", phase("phase1_greybox"));
  write("assets/ui/Bad_Name.svg", "");
  validate(0);

  write("games/live/phase.toml", phase("phase2_architecture"));
  write("games/live/src/main.luau", "--!strictly\nreturn 1");
  write("packages/core/src/init.spec.luau", "--!strict\n");
  validate(1, "games/live: missing", "main.luau: expected --!strict",
    "Bad_Name.svg: empty asset", "Bad_Name.svg: use lowercase");

  rmSync(join(cwd, "assets/ui/Bad_Name.svg"));
  write("assets/branding/Ignore_Me.svg", "");
  write("assets/ui/icon-1.svg", "<svg/>");
  write("games/live/src/generated/assets.luau", "return {}");
  write("games/live/src/main.luau", "--!strict\r\nreturn 1");
  write("games/live/tests/main.spec.luau", "--!strict\n");
  validate(0);

  write("games/live/assets/audio/click.wav", "");
  for (const id of ["phase3_production", "phase4_polish", "phase5_qa", "phase6_liveops"]) {
    write("games/live/phase.toml", phase(id));
    validate(1, "click.wav: empty asset");
  }
});
