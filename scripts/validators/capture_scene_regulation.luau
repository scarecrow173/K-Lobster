--!strict

local fs = require("@lune/fs")
local serde = require("@lune/serde")
local files = require("../files")
local CaptureScene = require("../../packages/replay-director/src/CaptureScene")
local reporter = require("./reporter")

local function validateScene(path: string, scene: any, report: reporter.Report)
	for _, issue in CaptureScene.validate(scene) do
		report(issue.code, path, issue.reason, issue.expect, issue.fix)
	end

	if type(scene) == "table" and type(scene.sceneId) == "string" then
		local moduleName = path:match("([^/\\]+)%.luau$")
		if moduleName ~= nil and scene.sceneId ~= moduleName then
			report(
				"CAPTURE_01",
				path,
				`sceneId '{scene.sceneId}' does not match module filename '{moduleName}'`,
				"sceneId equal to the module filename without .luau",
				"Rename either sceneId or the capture module so both use the same lower_snake_case id."
			)
		end
	end
end

local function validateProject(path: string, data: any, report: reporter.Report)
	local enabled = nil
	if type(data) == "table" and type(data.tree) == "table" then
		local service = data.tree.HttpService
		if type(service) == "table" and type(service["$properties"]) == "table" then
			enabled = service["$properties"].HttpEnabled
		end
	end
	if enabled == true then
		return
	end

	local reason = "HttpService.$properties.HttpEnabled is missing"
	if enabled ~= nil then
		reason = `HttpService.$properties.HttpEnabled is {tostring(enabled)}`
	end
	report(
		"CAPTURE_04",
		path,
		reason,
		"HttpEnabled true for every project that contains capture scenes",
		"Set tree.HttpService.$properties.HttpEnabled to true in default.project.json."
	)
end

local function scan(root: string, report: reporter.Report)
	local capturesRoot = root .. "/src/shared/captures"
	local sceneCount = 0
	if fs.isDir(capturesRoot) then
		files.walk(capturesRoot, function(path, name)
			if not name:match("%.luau$") or files.isSpec(name) then
				return
			end
			sceneCount += 1
			local modulePath = path:gsub("%.luau$", "")
			local ok, data = xpcall(function()
				return require(`../../{modulePath}`)
			end, debug.traceback)
			if not ok then
				report(
					"CAPTURE_MODULE",
					path,
					tostring(data),
					"A loadable pure data capture scene module",
					"Return CaptureSceneDefinition data without engine or game dependencies."
				)
				return
			end
			validateScene(path, data, report)
		end, true)
	end
	if sceneCount == 0 then
		return
	end

	local projectPath = root .. "/default.project.json"
	local ok, data = pcall(function()
		return serde.decode("json", fs.readFile(projectPath))
	end)
	if not ok then
		report(
			"CAPTURE_04",
			projectPath,
			`Unreadable project JSON: {tostring(data)}`,
			"HttpEnabled true for every project that contains capture scenes",
			"Set tree.HttpService.$properties.HttpEnabled to true in default.project.json."
		)
		return
	end
	validateProject(projectPath, data, report)
end

return {
	scan = scan,
	validateProject = validateProject,
	validateScene = validateScene,
}
