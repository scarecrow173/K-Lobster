--!strict

export type CameraKeyframe = {
	time: number,
	position: { number },
	lookAt: { number },
	fov: number?,
}

export type CaptureMode = "debug" | "cinematic"

export type CaptureSceneDefinition = {
	sceneId: string,
	sceneName: string?,
	mode: CaptureMode?,
	duration: number?,
	playbackSpeed: number?,
	prerollSeconds: number?,
	postrollSeconds: number?,
	replaySource: string?,
	cameraSpline: { CameraKeyframe },
}

export type Issue = {
	code: string,
	reason: string,
	expect: string,
	fix: string,
}

type CameraRigKey = {
	time: number,
	position: { x: number, y: number, z: number },
	target: { x: number, y: number, z: number },
	fov: number,
}

local DEFAULT_FOV = 70

local function finite(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function addIssue(issues: { Issue }, code: string, reason: string, expect: string, fix: string)
	table.insert(issues, {
		code = code,
		reason = reason,
		expect = expect,
		fix = fix,
	})
end

local function lowerSnakeCase(value: any): boolean
	return type(value) == "string"
		and value:match("^[a-z][a-z0-9_]*$") ~= nil
		and value:find("__", 1, true) == nil
		and value:sub(-1) ~= "_"
end

local function validateVector(value: any, label: string, issues: { Issue }): { number }?
	if type(value) ~= "table" then
		addIssue(
			issues,
			"CAPTURE_03",
			`{label} is {type(value)}, not a 3D vector array`,
			"position and lookAt must be arrays of exactly three finite numbers",
			"Write the vector as { x, y, z } array entries, for example { 10, 4, 0 }."
		)
		return nil
	end

	local count = 0
	local highest = 0
	local malformed = false
	for key in value do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
			malformed = true
		else
			count += 1
			highest = math.max(highest, key)
		end
	end
	if malformed or count ~= 3 or highest ~= 3 then
		addIssue(
			issues,
			"CAPTURE_03",
			`{label} must contain exactly three array components`,
			"position and lookAt must be arrays of exactly three finite numbers",
			"Write the vector as { x, y, z } array entries, for example { 10, 4, 0 }."
		)
		return nil
	end
	for component = 1, 3 do
		if not finite(value[component]) then
			addIssue(
				issues,
				"CAPTURE_03",
				`{label}[{component}] is not a finite number`,
				"position and lookAt must contain only finite numbers",
				"Replace NaN, infinity, nil and non-number components with finite coordinates."
			)
			return nil
		end
	end
	return value
end

local function validatePositiveNumber(scene: any, field: string, issues: { Issue })
	local value = scene[field]
	if value ~= nil and (not finite(value) or value <= 0) then
		addIssue(
			issues,
			"CAPTURE_03",
			`{field} must be a finite number greater than zero, got {tostring(value)}`,
			`{field} > 0 when the optional field is present`,
			`Remove {field} or set it to a positive finite value.`
		)
	end
end

local function validateNonnegativeSeconds(scene: any, field: string, issues: { Issue })
	local value = scene[field]
	if value ~= nil and (not finite(value) or value < 0) then
		addIssue(
			issues,
			"CAPTURE_03",
			`{field} must be a finite nonnegative number, got {tostring(value)}`,
			`{field} >= 0 when the optional field is present`,
			`Remove {field} or set it to zero or a positive number of seconds.`
		)
	end
end

local function validate(scene: any): { Issue }
	local issues: { Issue } = {}
	if type(scene) ~= "table" then
		addIssue(
			issues,
			"CAPTURE_SCHEMA",
			`capture scene is {type(scene)}, not a table`,
			"A CaptureSceneDefinition table",
			"Return a pure data table from the capture scene module."
		)
		return issues
	end

	if not lowerSnakeCase(scene.sceneId) then
		addIssue(
			issues,
			"CAPTURE_01",
			`sceneId must be lower_snake_case, got {tostring(scene.sceneId)}`,
			"A lower_snake_case sceneId matching the module filename",
			"Use lowercase letters, digits and single underscores, and keep sceneId equal to the module filename."
		)
	end
	if scene.sceneName ~= nil and type(scene.sceneName) ~= "string" then
		addIssue(
			issues,
			"CAPTURE_SCHEMA",
			`sceneName must be a string when present, got {type(scene.sceneName)}`,
			"Optional sceneName as a string",
			"Remove sceneName or set it to the OBS scene name."
		)
	end
	if scene.mode ~= nil and scene.mode ~= "debug" and scene.mode ~= "cinematic" then
		addIssue(
			issues,
			"CAPTURE_SCHEMA",
			`mode must be "debug" or "cinematic", got {tostring(scene.mode)}`,
			'Optional mode as "debug" or "cinematic"; omitted mode means cinematic',
			'Remove mode or set it to "debug" when the capture must preserve HUD, CoreGui and cursor.'
		)
	end
	if scene.replaySource ~= nil and type(scene.replaySource) ~= "string" then
		addIssue(
			issues,
			"CAPTURE_SCHEMA",
			`replaySource must be a string when present, got {type(scene.replaySource)}`,
			"Optional replaySource as a string",
			"Remove replaySource or set it to a replay data identifier."
		)
	end

	validatePositiveNumber(scene, "duration", issues)
	validatePositiveNumber(scene, "playbackSpeed", issues)
	validateNonnegativeSeconds(scene, "prerollSeconds", issues)
	validateNonnegativeSeconds(scene, "postrollSeconds", issues)

	local spline = scene.cameraSpline
	if type(spline) ~= "table" then
		addIssue(
			issues,
			"CAPTURE_02",
			`cameraSpline is {type(spline)}, not an array`,
			"At least two camera keyframes with finite times in strict ascending order",
			"Define cameraSpline as an ordered array of keyframes."
		)
		return issues
	end

	local count = 0
	local highest = 0
	local malformedArray = false
	for key in spline do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
			malformedArray = true
		else
			count += 1
			highest = math.max(highest, key)
		end
	end
	if malformedArray or count ~= highest then
		addIssue(
			issues,
			"CAPTURE_02",
			"cameraSpline must be a contiguous ordered array",
			"At least two camera keyframes with finite times in strict ascending order",
			"Remove holes and map keys from cameraSpline."
		)
		return issues
	end
	if count < 2 then
		addIssue(
			issues,
			"CAPTURE_02",
			`cameraSpline has {count} keyframe(s)`,
			"At least two camera keyframes so spline interpolation is defined",
			"Add a start and end keyframe."
		)
		return issues
	end

	local previousTime: number? = nil
	for index = 1, count do
		local keyframe = spline[index]
		local label = `cameraSpline[{index}]`
		if type(keyframe) ~= "table" then
			addIssue(
				issues,
				"CAPTURE_02",
				`{label} is {type(keyframe)}, not a keyframe table`,
				"Each keyframe must contain time, position and lookAt",
				"Replace the malformed entry with a camera keyframe table."
			)
			continue
		end

		if not finite(keyframe.time) or keyframe.time < 0 then
			addIssue(
				issues,
				"CAPTURE_02",
				`{label}.time must be finite and nonnegative, got {tostring(keyframe.time)}`,
				"Keyframe times must be finite numbers >= 0 in strict ascending order",
				"Set the keyframe time to a nonnegative number."
			)
		elseif previousTime ~= nil and keyframe.time <= previousTime then
			addIssue(
				issues,
				"CAPTURE_02",
				`{label}.time goes backward or repeats: {keyframe.time} after {previousTime}`,
				"Keyframe times in strict ascending order with no duplicates",
				"Increase each later keyframe time."
			)
		else
			previousTime = keyframe.time
		end

		local position = validateVector(keyframe.position, `{label}.position`, issues)
		local lookAt = validateVector(keyframe.lookAt, `{label}.lookAt`, issues)
		if
			position ~= nil
			and lookAt ~= nil
			and position[1] == lookAt[1]
			and position[2] == lookAt[2]
			and position[3] == lookAt[3]
		then
			addIssue(
				issues,
				"CAPTURE_03",
				`{label}.position and {label}.lookAt are the same coordinate`,
				"position must differ from lookAt so CFrame.lookAt has a nonzero direction",
				"Move the camera position away from its target."
			)
		end

		local fov = keyframe.fov
		if fov ~= nil and (not finite(fov) or fov < 10 or fov > 120) then
			addIssue(
				issues,
				"CAPTURE_03",
				`{label}.fov must be within [10, 120], got {tostring(fov)}`,
				"fov between 10 and 120 inclusive, or omitted for the 70 degree default",
				"Set fov to a valid camera field of view or remove the field."
			)
		end
	end

	return issues
end

local function assertValid(scene: CaptureSceneDefinition)
	local issues = validate(scene)
	if #issues > 0 then
		local first = issues[1]
		error(`invalid capture scene [{first.code}] {first.reason}`, 3)
	end
end

local function keys(scene: CaptureSceneDefinition): { CameraRigKey }
	assertValid(scene)
	local result = table.create(#scene.cameraSpline)
	for index, keyframe in scene.cameraSpline do
		result[index] = {
			time = keyframe.time,
			position = {
				x = keyframe.position[1],
				y = keyframe.position[2],
				z = keyframe.position[3],
			},
			target = {
				x = keyframe.lookAt[1],
				y = keyframe.lookAt[2],
				z = keyframe.lookAt[3],
			},
			fov = keyframe.fov or DEFAULT_FOV,
		}
	end
	return result
end

local function duration(scene: CaptureSceneDefinition): number
	assertValid(scene)
	if scene.duration ~= nil then
		return scene.duration
	end
	return scene.cameraSpline[#scene.cameraSpline].time
end

return table.freeze({
	validate = validate,
	keys = keys,
	duration = duration,
})
