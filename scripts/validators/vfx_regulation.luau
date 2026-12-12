--!strict

local files = require("../files")
local VfxKit = require("../../packages/vfx-kit/src")
local reporter = require("./reporter")

type Keys = { [string]: boolean }

local function validate(path: string, name: string, preset: any, shared: Keys, own: Keys, report: reporter.Report)
	local target = `{path}::{name}`
	for _, issue in VfxKit.validatePreset(preset) do
		report(
			"VFX_SCHEMA",
			target,
			issue,
			"A complete VfxPreset table",
			"Define the preset with the typed fields exported by packages/vfx-kit."
		)
	end
	if type(preset) ~= "table" then
		return
	end
	if type(preset.rate) == "number" and preset.rate > 100 then
		report(
			"VFX_RATE",
			target,
			`rate={preset.rate}`,
			"rate <= 100 particles per second",
			"Lower continuous emission or use a short burst; mobile effects must stay within the shared budget."
		)
	end
	if type(preset.burstCount) == "number" and preset.burstCount > 80 then
		report(
			"VFX_BURST",
			target,
			`burstCount={preset.burstCount}`,
			"burstCount <= 80 particles",
			"Split the effect into sequential smaller bursts or reduce the count."
		)
	end
	if type(preset.lifetime) == "table" and type(preset.lifetime.max) == "number" and preset.lifetime.max > 10 then
		report(
			"VFX_LIFETIME",
			target,
			`lifetime.max={preset.lifetime.max}`,
			"lifetime.max <= 10 seconds",
			"Shorten the particle lifetime or fade the effect out before ten seconds."
		)
	end
	if
		type(preset.textureAssetKey) == "string" and not (shared[preset.textureAssetKey] or own[preset.textureAssetKey])
	then
		report(
			"VFX_TEXTURE",
			target,
			`Unknown textureAssetKey: {preset.textureAssetKey}`,
			"An existing shared or game-local asset path",
			"Add the SVG mask under an Asphalt input or correct textureAssetKey."
		)
	end
end

local function scan(root: string, shared: Keys, own: Keys, report: reporter.Report)
	files.walk(root, function(path, name)
		if not name:match("%.vfx%.luau$") then
			return
		end
		local modulePath = path:gsub("%.luau$", "")
		local ok, data = xpcall(function()
			return require(`../../{modulePath}`)
		end, debug.traceback)
		if not ok then
			report(
				"VFX_MODULE",
				path,
				tostring(data),
				"A loadable pure Luau preset module",
				"Return preset data without engine dependencies."
			)
			return
		end
		if type(data) ~= "table" then
			report(
				"VFX_MODULE",
				path,
				`Returned {type(data)}`,
				"A preset table or map of presets",
				"Return a table from the .vfx.luau module."
			)
			return
		end
		if data.textureAssetKey ~= nil then
			validate(path, name:gsub("%.vfx%.luau$", ""), data, shared, own, report)
			return
		end
		for presetName, preset in data do
			if type(presetName) == "string" then
				validate(path, presetName, preset, shared, own, report)
			end
		end
	end, true)
end

return { scan = scan, validate = validate }
