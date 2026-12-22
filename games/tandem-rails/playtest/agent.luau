--!nonstrict

local process = require("@lune/process")
local serde = require("@lune/serde")
local play = require("./playRound")
local trial = {
	variant = process.args[1],
	players = serde.decode("json", process.args[2]),
	offset = tonumber(process.args[3]),
	intro = process.args[4],
	controllers = if process.args[5] then serde.decode("json", process.args[5]) else nil,
	recording = if process.args[6] then serde.decode("json", process.args[6]) else nil,
	opponent = process.args[7],
}

local controllers = trial.controllers
if controllers ~= nil then
	assert(type(controllers) == "table", "controllers must be a role mapping")
	assert(type(trial.players) == "table", "players must be a role mapping")
	local validControllers = { agent = true, ["fixed-policy"] = true, recorded = true, cpu = true }
	local roles = { "Front", "Rear", "Cat" }
	local knownRole = { Front = true, Rear = true, Cat = true }
	for role, controller in pairs(controllers) do
		assert(knownRole[role], `unknown seat: {tostring(role)}`)
		assert(
			type(controller) == "string" and validControllers[controller],
			`unsupported controller: {tostring(controller)}`
		)
	end

	local function controllerFor(role)
		if controllers[role] ~= nil then
			return controllers[role]
		end
		if role == "Cat" then
			return "cpu"
		end
		return if trial.players[role] ~= nil then "agent" else "cpu"
	end
	for _, role in roles do
		local controller = controllerFor(role)
		if controller ~= "cpu" then
			assert(type(trial.players[role]) == "table", `missing noncpu player profile: {role}`)
		end
	end
	assert(controllers.Cat ~= "fixed-policy", "fixed-policy has no Cat implementation")
	if controllers.Cat ~= nil and controllers.Cat ~= "cpu" then
		local controlledOpponent = { Attacker = true, Chaser = true, Director = true, HybridCat = true }
		assert(
			type(trial.opponent) == "string" and controlledOpponent[trial.opponent],
			"controlled Cat requires a controlled opponent variant"
		)
	end

	local recording = trial.recording or {}
	assert(type(recording) == "table", "recording must be a list")
	local lastAt = 0
	for _, item in ipairs(recording) do
		assert(type(item) == "table", "recording entries must be objects")
		local keyCount = 0
		for field in pairs(item) do
			keyCount += 1
			assert(field == "at" or field == "seat" or field == "action", "recording entries contain unknown fields")
		end
		assert(keyCount == 3, "recording entries require at, seat and action")
		assert(
			type(item.at) == "number"
				and item.at == item.at
				and item.at ~= math.huge
				and item.at ~= -math.huge
				and item.at >= 0
				and item.at >= lastAt,
			"recording times must be finite, nonnegative and ordered"
		)
		assert(type(item.seat) == "string" and knownRole[item.seat], `unknown recording seat: {tostring(item.seat)}`)
		assert(
			type(item.action) == "string" and string.match(item.action, "^[A-Za-z0-9_-]+$") ~= nil,
			"recording actions must be simple nonempty identifiers"
		)
		assert(controllerFor(item.seat) == "recorded", `recording seat is not recorded: {item.seat}`)
		lastAt = item.at
	end
	for key in pairs(recording) do
		assert(
			type(key) == "number" and key % 1 == 0 and key >= 1 and key <= #recording,
			"recording must be an ordered list"
		)
	end

	local normalizedControllers = {}
	for _, role in roles do
		normalizedControllers[role] = controllerFor(role)
	end
	trial.controllers = normalizedControllers
end

print(serde.encode("json", { result = play(trial) }))
