--!strict

export type SceneEntry = {
	name: string,
	scene: any,
}

export type Config = {
	loadScenes: () -> { SceneEntry },
	invoke: (starting: boolean, sceneId: string) -> string,
	decodeJson: (encoded: string) -> any,
	runScene: (scene: any, transport: (starting: boolean) -> any) -> any,
}

local CaptureClientController = {}

local function failure(message: string): { [string]: any }
	return { ok = false, error = message }
end

function CaptureClientController.new(config: Config)
	assert(type(config) == "table", "CaptureClientController.new requires a config table")
	assert(type(config.loadScenes) == "function", "CaptureClientController.new requires loadScenes")
	assert(type(config.invoke) == "function", "CaptureClientController.new requires invoke")
	assert(type(config.decodeJson) == "function", "CaptureClientController.new requires decodeJson")
	assert(type(config.runScene) == "function", "CaptureClientController.new requires runScene")

	local scenes: { [string]: any } = {}
	local loadOk, entries = pcall(config.loadScenes)
	if loadOk and type(entries) == "table" then
		for _, entry in entries do
			if type(entry) == "table" and type(entry.name) == "string" and entry.name:match("%S") ~= nil then
				if type(entry.scene) == "table" and entry.scene.sceneId == entry.name then
					scenes[entry.name] = entry.scene
				end
			end
		end
	end

	local function transport(starting: boolean, sceneId: string): { [string]: any }
		local invokeOk, encoded = pcall(config.invoke, starting, sceneId)
		if not invokeOk then
			return failure(`capture transport failed: {tostring(encoded)}`)
		end
		if type(encoded) ~= "string" then
			return failure("capture transport returned a non-string response")
		end

		local decodeOk, decoded = pcall(config.decodeJson, encoded)
		if not decodeOk then
			return failure(`capture response was not valid JSON: {tostring(decoded)}`)
		end
		if type(decoded) ~= "table" then
			return failure("capture response was not a JSON object")
		end
		return decoded
	end

	local function isRegistered(sceneId: string): boolean
		return scenes[sceneId] ~= nil
	end

	local function captureScene(sceneId: any): { [string]: any }
		if type(sceneId) ~= "string" or sceneId:match("%S") == nil then
			return failure("captureScene requires a nonempty sceneId")
		end
		local scene = scenes[sceneId]
		if scene == nil then
			return failure(`unknown capture scene: {sceneId}`)
		end

		local runOk, result = pcall(config.runScene, scene, function(starting: boolean)
			return transport(starting, sceneId)
		end)
		if not runOk then
			return failure(tostring(result))
		end
		if type(result) ~= "table" then
			return failure("capture scene did not return a structured result")
		end
		return result
	end

	return table.freeze({
		isRegistered = isRegistered,
		captureScene = captureScene,
	})
end

return table.freeze(CaptureClientController)
