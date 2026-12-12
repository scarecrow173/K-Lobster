--!strict

local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local files = require("../files")
local model = require("./datamodel_gimmicks")
local wave = require("./wav")
local reporter = require("./reporter")

local function catalog(report: reporter.Report): { [string]: boolean }
	local ok, paths = pcall(function()
		local config = serde.decode("toml", fs.readFile("asphalt.toml"))
		local globs = {}
		for _, input in config.inputs do
			if
				type(input.path) ~= "string"
				or type(input.output_path) ~= "string"
				or not input.output_path:find("%S")
			then
				error("Invalid path or output_path")
			end
			table.insert(globs, input.path)
		end
		local result = process.exec("node", {
			"-e",
			[[const fs = require('node:fs');
const paths = fs.globSync(JSON.parse(process.argv[1])).map(p => p.replaceAll('\\', '/'));
process.stdout.write(JSON.stringify(paths));]],
			serde.encode("json", globs),
		})
		if not result.ok then
			error(result.stderr)
		end
		return serde.decode("json", result.stdout)
	end)
	local registered = {}
	if not ok then
		report(
			"ASPHALT_CONFIG",
			"asphalt.toml",
			tostring(paths),
			"Inputs with path globs and output_path",
			"Repair [inputs] and verify with mise run assets:debug."
		)
	else
		for _, path in paths do
			if path:match("^assets/branding/") then
				report(
					"ASPHALT_BRANDING",
					path,
					"Logo matches a game input",
					"No branding files in game assets",
					"Narrow the input glob in asphalt.toml."
				)
			else
				registered[path] = true
			end
		end
	end
	return registered
end

local function svg(path: string, report: reporter.Report)
	local text = fs.readFile(path):gsub("<!%-%-.-%-%->", "")
	local root = text:match("<svg%s[^>]*>") or ""
	local box = root:match('%sviewBox%s*=%s*"([^"]+)"') or root:match("%sviewBox%s*=%s*'([^']+)'")
	local numbers = {}
	for token in (box or ""):gmatch("[^%s,]+") do
		local n = tonumber(token)
		if not n or not (math.abs(n) < math.huge) then
			box = nil
			break
		end
		table.insert(numbers, n)
	end
	if not box or #numbers ~= 4 or numbers[3] <= 0 or numbers[4] <= 0 then
		report(
			"SVG_VIEWBOX",
			path,
			"Missing or invalid viewBox on svg",
			"Four numbers with positive width and height",
			'Add viewBox="0 0 64 64" adjusted to the artwork.'
		)
	end
	if text:lower():find("<image[%s/>]") or text:lower():find("<[%w_.%-]+:image[%s/>]") then
		report(
			"SVG_IMAGE",
			path,
			"Embedded image element",
			"Vector shapes only",
			"Replace the image with paths or export a standalone PNG."
		)
	end
end

local function mesh(path: string, ext: string, report: reporter.Report)
	local bytes = fs.readFile(path)
	if ext == "obj" then
		local lines = "\n" .. bytes
		if lines:find("\n[ \t]*v%s+[%d.+%-]") and lines:find("\n[ \t]*f%s+[%d%-]") then
			return
		end
	elseif bytes:sub(1, 23) == "Kaydara FBX Binary  \0\26\0" and #bytes > 27 then
		return
	elseif bytes:find("FBXHeaderExtension:", 1, true) and bytes:find("Objects:", 1, true) then
		return
	end
	report(
		"MESH_FORMAT",
		path,
		`Missing {ext} structure`,
		if ext == "obj" then "OBJ vertex and face records" else "Binary FBX header or ASCII FBX sections",
		"Select the mesh in Blender and export it again in the format matching the extension."
	)
end

local function scan(root: string, registered: { [string]: boolean }, report: reporter.Report)
	local keys = {}
	if not fs.isDir(root) then
		return keys
	end
	files.walk(root, function(path, name)
		if name == ".gitkeep" then
			return
		end
		if not name:match("^[a-z][a-z0-9_]*%.[a-z0-9]+$") or name:find("__", 1, true) or name:find("_%.") then
			report(
				"ASSET_NAME",
				path,
				`Invalid filename '{name}'`,
				"lower_snake_case with a lowercase extension",
				"Rename the file (e.g. coin_icon.svg), update references and regenerate assets."
			)
		end
		if fs.metadata(path).size == 0 then
			report(
				"ASSET_EMPTY",
				path,
				"0 bytes",
				"Nonempty source",
				"Export the original again or remove the unused file."
			)
			return
		end
		local ext = name:match("%.([^.]+)$")
		if ext == "svg" then
			svg(path, report)
		elseif ext == "wav" then
			wave(path, report)
		elseif ext == "obj" or ext == "fbx" then
			mesh(path, ext, report)
		elseif ext == "rbxm" or ext == "rbxl" then
			model.scan(path, true, report)
		end
		if path:match("^assets/branding/") then
			return
		end
		if ext == "svg" or ext == "png" or ext == "wav" or ext == "ogg" then
			if not registered[path] then
				report(
					"ASPHALT_INPUT",
					path,
					"No matching Asphalt input",
					"A registered game asset",
					"Correct the file location or add its glob to asphalt.toml."
				)
				return
			end
		end
		keys[path] = true
	end, false)
	return keys
end

return { catalog = catalog, scan = scan }
