--!strict

local ClientLogic = {}

local opponents = table.freeze({
	CPU = true,
	Attacker = true,
	Chaser = true,
	Director = true,
	HybridCat = true,
})

local opponentNames = table.freeze({
	CPU = "CPU",
	Attacker = "アタッカー",
	Chaser = "チェイサー",
	Director = "ディレクター",
	HybridCat = "ハイブリッド猫",
})

local observationOrder = table.freeze({ "cart", "cat", "overview" })
local observationNames = table.freeze({
	cart = "トロッコ",
	cat = "猫",
	overview = "全景",
})
local spectatorKinds = table.freeze({
	replay = true,
	live = true,
})
local spectatorStatuses = table.freeze({
	connecting = true,
	live = true,
	failed = true,
})

local function numberValue(value: any, fallback: number): number
	if type(value) == "number" and value == value and math.abs(value) < math.huge then
		return value
	end
	return fallback
end

function ClientLogic.readExtended(values: { any })
	local opponentValue = values[24]
	local opponent = if type(opponentValue) == "string" and opponents[opponentValue] then opponentValue else "CPU"
	local rotation = math.floor(numberValue(values[30], 0) + 0.5)
	local kindValue = values[31]
	local statusValue = values[32]
	local spectatorKind = if type(kindValue) == "string" and spectatorKinds[kindValue] then kindValue else ""
	local spectatorStatus = if type(statusValue) == "string" and spectatorStatuses[statusValue] then statusValue else ""
	if spectatorKind ~= "live" then
		spectatorStatus = ""
	end
	return {
		opponent = opponent,
		catLane = numberValue(values[25], 0),
		catCooldown = math.max(0, numberValue(values[26], 0)),
		trapLane = numberValue(values[27], 0),
		trapAt = math.max(0, numberValue(values[28], 0)),
		catEnergy = math.max(0, numberValue(values[29], 0)),
		rotation = math.clamp(rotation, 0, 3),
		hasCatState = opponentValue ~= nil,
		spectatorKind = spectatorKind,
		spectatorStatus = spectatorStatus,
	}
end

function ClientLogic.opponentName(opponent: string): string
	return opponentNames[opponent] or opponentNames.CPU
end

function ClientLogic.energyPercent(energy: number, maximum: number): number
	if maximum <= 0 then
		return 0
	end
	return math.clamp((energy / maximum) * 100, 0, 100)
end

function ClientLogic.observationAfter(current: string): string
	for index, target in observationOrder do
		if target == current then
			return observationOrder[(index % #observationOrder) + 1]
		end
	end
	return observationOrder[1]
end

function ClientLogic.observationName(target: string): string
	return observationNames[target] or observationNames.cart
end

function ClientLogic.rotationName(rotation: number): string
	if rotation <= 0 then
		return "OFF"
	end
	return `{rotation}/3`
end

function ClientLogic.spectatorLabel(kind: string, status: string): string
	if kind == "replay" then
		return "AIリプレイ"
	end
	if kind ~= "live" then
		return ""
	end
	if status == "connecting" then
		return "LIVE AI 接続中"
	end
	if status == "live" then
		return "LIVE AI 稼働中"
	end
	if status == "failed" then
		return "LIVE AI 接続失敗"
	end
	return "LIVE AI"
end

function ClientLogic.catJoinAllowed(status: string, opponent: string): boolean
	return status ~= "Running" or opponent ~= "CPU"
end

function ClientLogic.catActionAllowed(action: string, opponent: string): boolean
	if opponent == "CPU" then
		return false
	end
	if action == "CatLeft" or action == "CatRight" then
		return true
	end
	if action == "CatDash" then
		return opponent == "Chaser" or opponent == "HybridCat"
	end
	if action == "CatTackle" or action == "CatPunch" then
		return opponent == "Attacker" or opponent == "HybridCat"
	end
	if action == "CatTrap" then
		return opponent == "Director" or opponent == "HybridCat"
	end
	return false
end

function ClientLogic.catActions(opponent: string): { string }
	local actions: { string } = {}
	for _, action in { "CatLeft", "CatRight", "CatDash", "CatTackle", "CatPunch", "CatTrap" } do
		if ClientLogic.catActionAllowed(action, opponent) then
			table.insert(actions, action)
		end
	end
	return actions
end

function ClientLogic.trapRemaining(elapsed: number, trapAt: number): number?
	if trapAt <= 0 then
		return nil
	end
	return math.max(0, trapAt - elapsed)
end

function ClientLogic.resultTitle(status: string, role: string): string
	if status == "Clear" then
		if role == "Cat" then
			return "逃げられた…"
		end
		if role == "Spectator" then
			return "トロッコが逃げ切った！"
		end
		return "ゴール！"
	end
	if role == "Cat" then
		return "捕まえた！"
	end
	if role == "Spectator" then
		return "猫が追いついた！"
	end
	return "失敗…"
end

return table.freeze(ClientLogic)
