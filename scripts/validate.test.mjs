import { strict as assert } from "node:assert";
import { spawnSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";

function fixture(t) {
  const cwd = mkdtempSync(join(tmpdir(), "k-lobster-"));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  cpSync("scripts", join(cwd, "scripts"), { recursive: true });
  cpSync("packages/vfx-kit", join(cwd, "packages/vfx-kit"), { recursive: true });
  cpSync("packages/replay-director", join(cwd, "packages/replay-director"), { recursive: true });
  mkdirSync(join(cwd, "build"));
  const write = (path, content) => {
    const file = join(cwd, path);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, content);
  };
  function run(cmd, args, status = 0, ...messages) {
    const result = spawnSync(cmd, args, { cwd, encoding: "utf8" });
    if (result.error) throw result.error;
    assert.equal(result.status, status, result.stdout + result.stderr);
    for (const text of messages) assert.ok(result.stderr.includes(text), result.stderr);
    if (status) {
      const lines = result.stderr.trimEnd().split(/\r?\n/);
      const summary = lines.pop();
      assert.match(summary, /^[1-9]\d* violation\(s\)$/);
      assert.equal(lines.length, Number.parseInt(summary, 10) * 4, result.stderr);
      for (let i = 0; i < lines.length; i += 4) {
        assert.match(lines[i], /^\[[A-Z0-9_]+\] \S/);
        assert.match(lines[i + 1], /^  Reason : \S/);
        assert.match(lines[i + 2], /^  Expect : \S/);
        assert.match(lines[i + 3], /^  Fix    : \S/);
      }
    }
    return result;
  }
  const validate = (...expected) => run("lune", ["run", "scripts/validate.luau"], ...expected);
  const phase = (id) => `current_phase = "${id}"\nexit_gate = "pending"\nevidence = ""\n`;
  function build(name, tags = []) {
    const project = `games/${name}/default.project.json`;
    write(project, JSON.stringify({ name, tree: {
      $className: "DataModel", Workspace: { Door: { $className: "Part", $properties: { Tags: tags } } },
    } }));
    run("rojo", ["build", project, "-o", `build/${name}.rbxl`]);
  }
  return { cwd, write, validate, phase, build };
}

test("validate game phases, built places, shared assets and event references", (t) => {
  const { cwd, write, validate, phase, build } = fixture(t);

  write("asphalt.toml", '[inputs.Ui]\npath="assets/ui/**/*.svg"\noutput_path="generated"\n[inputs.Vfx]\npath="assets/vfx/**/*.svg"\noutput_path="generated"\n');
  write("assets/vfx/pipeline_probe_spark.svg", '<svg viewBox="0 0 4 4"/>');
  write("packages/core/src/init.spec.luau", "--!strict\n");
  write("games/prototype/src/main.luau", "return 1");
  build("prototype", ["InteractableGimmick"]);
  validate(1, "[PHASE_FILE] games/prototype/phase.toml");
  write("games/prototype/phase.toml", phase("unknown"));
  validate(1, "[PHASE_ID]");
  write("games/prototype/phase.toml", phase("phase1_greybox").replace("pending", "approved"));
  validate(1, "[PHASE_EVIDENCE]");
  write("games/prototype/phase.toml", phase("phase1_greybox"));
  write("assets/ui/Bad_Name.svg", "<svg><image/></svg>");
  validate(1, "[ASSET_NAME]", "[SVG_VIEWBOX]", "[SVG_IMAGE]");
  rmSync(join(cwd, "assets/ui/Bad_Name.svg"));
  write("assets/ui/icon_1.svg", '<svg viewBox="0 0 4 4"/>');
  write("assets/branding/logo.svg", '<svg viewBox="0 0 4 4"/>');
  write("assets/meshes/triangle.obj", "v 0 0 0\n");
  validate(1, "[MESH_FORMAT]");
  write("assets/meshes/triangle.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n");
  validate();

  build("live", ["InteractableGimmick"]);
  write("games/live/phase.toml", phase("phase2_architecture"));
  write("games/live/src/main.luau", "--!strictly\nreturn 1");
  validate(1, "[TEST_REQUIRED] games/live", "[LUAU_STRICT]", "[GIMMICK_ATTRIBUTE] build/live.rbxl::Workspace.Door");
  build("live");
  write("games/live/src/generated/assets.luau", "return {}");
  write("games/live/src/main.luau", "--!strict\r\nreturn 1");
  write("games/live/tests/main.spec.luau", "--!strict\n");
  write("games/live/intro.event.json", '{"steps":[{"duration":-1,"asset":"assets/branding/logo.svg"}]}');
  validate(1, "[EVENT_DURATION]", "[EVENT_ASSET]");
  write("games/live/intro.event.json", '{"steps":[{"duration":0,"asset":"assets/ui/icon_1.svg"}]}');
  validate();

  // Mono float32, one frame, with a padded odd-length metadata chunk before fmt.
  const wav = Buffer.from(
    "5249464632000000574156454a554e4b010000000000" +
    "666d7420100000000300010080bb000000ee020004002000" +
    "646174610400000000000000", "hex");
  write("assets/audio/bad.wav", wav);
  validate(1, "[ASPHALT_INPUT]");
  write("asphalt.toml", '[inputs.Media]\npath="assets/{ui,audio,vfx}/**/*.{svg,wav}"\noutput_path="generated"\n');
  validate();
  wav.writeUInt32LE(22050, 34);
  wav.writeUInt32LE(22050 * 4, 38);
  write("assets/audio/bad.wav", wav);
  validate(1, "[WAV_RATE]");
  rmSync(join(cwd, "assets/audio/bad.wav"));
  write("games/live/assets/audio/click.wav", "");
  for (const id of ["phase3_production", "phase4_polish", "phase5_qa", "phase6_liveops"]) {
    write("games/live/phase.toml", phase(id));
    validate(1, "[ASSET_EMPTY] games/live/assets/audio/click.wav");
  }
});

test("capture scene validation covers malformed scenes and HttpEnabled in every phase", (t) => {
  const { write, validate, phase, build } = fixture(t);

  write("asphalt.toml", '[inputs.Ui]\npath="assets/ui/**/*.svg"\noutput_path="generated"\n[inputs.Vfx]\npath="assets/vfx/**/*.svg"\noutput_path="generated"\n');
  write("assets/vfx/pipeline_probe_spark.svg", '<svg viewBox="0 0 4 4"/>');
  build("probe");
  write("games/probe/phase.toml", phase("phase1_greybox"));

  const project = (enabled) => JSON.stringify({ name: "probe", tree: {
    $className: "DataModel",
    HttpService: { $className: "HttpService", $properties: { HttpEnabled: enabled } },
    Workspace: { Door: { $className: "Part" } },
  } });
  const scene = ({ id = "probe_cut", times = [0, 1], position = "{ 10, 4, 0 }" } = {}) => `--!strict
return {
	sceneId = "${id}",
	cameraSpline = {
		{ time = ${times[0]}, position = ${position}, lookAt = { 0, 1, 0 } },
		{ time = ${times[1]}, position = { 0, 4, 10 }, lookAt = { 0, 1, 0 } },
	},
}
`;
  const writeScene = (options) => write("games/probe/src/shared/captures/probe_cut.luau", scene(options));

  writeScene();
  write("games/probe/default.project.json", project(undefined));
  validate(1, "[CAPTURE_04] games/probe/default.project.json");

  write("games/probe/default.project.json", project(true));
  validate();

  writeScene({ id: "ProbeCut" });
  validate(1, "[CAPTURE_01] games/probe/src/shared/captures/probe_cut.luau");

  writeScene({ times: [1, 0.5] });
  validate(1, "[CAPTURE_02] games/probe/src/shared/captures/probe_cut.luau");

  writeScene({ position: "{ 0, 1, 0 }" });
  validate(1, "[CAPTURE_03] games/probe/src/shared/captures/probe_cut.luau");

  writeScene();
  write("games/probe/default.project.json", project(false));
  validate(1, "[CAPTURE_04] games/probe/default.project.json");
});

test("input abstraction validation is phase gated and package enforced", (t) => {
  const { write, validate, phase, build } = fixture(t);

  write("asphalt.toml", '[inputs.Ui]\npath="assets/ui/**/*.svg"\noutput_path="generated"\n[inputs.Vfx]\npath="assets/vfx/**/*.svg"\noutput_path="generated"\n');
  write("assets/vfx/pipeline_probe_spark.svg", '<svg viewBox="0 0 4 4"/>');
  build("probe");
  write("games/probe/phase.toml", phase("phase1_greybox"));
  write("games/probe/tests/progress.spec.luau", "--!strict\n");
  write("packages/input-user/src/init.spec.luau", "--!strict\n");
  write("packages/input-user/src/init.luau", `--!strict
-- game:GetService("UserInputService")
--[[ ContextActionService.BindAction ]]
local example = "UserInputService.InputBegan game:GetService('ContextActionService')"
local longExample = [[UserInputService:GetMousePosition()]]
local interpolated = \`UserInputService.InputBegan game:GetService("ContextActionService")\`
local UserInputServiceMock = {}
UserInputServiceMock.InputBegan = nil
local ContextActionServiceMock = {}
ContextActionServiceMock.BindAction = nil
type ServiceFields = {
	UserInputService: string,
	ContextActionService: string,
}
return example .. longExample .. interpolated
`);
  write("packages/action-bus/src/init.spec.luau", "--!strict\n");
  write("packages/action-bus/src/init.luau", `--!strict
local input = game:GetService("UserInputService")
return input
`);
  write("games/probe/src/main.luau", `--!strict
local began = UserInputService . InputBegan
ContextActionService : BindAction("Jump", function() end, false)
local service = game:GetService([[ContextActionService]])
return began
`);

  assert.equal(validate().stderr, "");

  write("packages/input-user/src/init.luau", `--!strict
local input = game : GetService ( "UserInputService" )
return input
`);
  validate(
    1,
    "[ARCH_INPUT_01] packages/input-user/src/init.luau:2",
    "Reason : 生の入力サービスが直接参照されているため、Auto Play / Agentic Play / Replay が動作しなくなります。",
    "Expect : すべてのプレイヤー入力は `packages/action-bus` を経由して購読すること。",
    "Fix    : 直接参照を削除し、`ActionBus` にアクションを定義して購読してください。",
    "1 violation(s)",
  );

  write("packages/input-user/src/init.luau", `--!strict
-- [example] a line comment that must not hide the rest of this file
local parenthesized = game:GetService([[UserInputService]])
local direct = game:GetService [[ContextActionService]]
return parenthesized
`);
  validate(
    1,
    "[ARCH_INPUT_01] packages/input-user/src/init.luau:3",
    "[ARCH_INPUT_01] packages/input-user/src/init.luau:4",
    "2 violation(s)",
  );

  write("packages/input-user/src/init.luau", `--!strict
return nil
`);
  write("games/probe/phase.toml", phase("phase2_architecture"));
  validate(
    1,
    "[ARCH_INPUT_01] games/probe/src/main.luau:2",
    "[ARCH_INPUT_01] games/probe/src/main.luau:3",
    "[ARCH_INPUT_01] games/probe/src/main.luau:4",
    "3 violation(s)",
  );
});
