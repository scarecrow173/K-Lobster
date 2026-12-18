--!strict

local Lobby = {}

export type Seat = "Front" | "Rear" | "Cat"
export type RoleName = Seat | "Spectator"
export type Opponent = "CPU" | "Attacker" | "Chaser" | "Director" | "HybridCat"
export type PlayerKey = any
export type Occupants = {
	Front: PlayerKey?,
	Rear: PlayerKey?,
	Cat: PlayerKey?,
}
export type Session = {
	occupants: Occupants,
	roles: { [PlayerKey]: Seat },
	opponent: Opponent,
	rotation: number,
	roundRotated: boolean,
}

local opponents = table.freeze({ "CPU", "Attacker", "Chaser", "Director", "HybridCat" })

function Lobby.new(): Session
	return {
		occupants = {
			Front = nil,
			Rear = nil,
			Cat = nil,
		},
		roles = {},
		opponent = "CPU",
		rotation = 0,
		roundRotated = false,
	}
end

local function vacate(session: Session, player: PlayerKey): Seat?
	local role = session.roles[player]
	if role == nil then
		return nil
	end
	session.occupants[role] = nil
	session.roles[player] = nil
	return role
end

function Lobby.role(session: Session, player: PlayerKey): RoleName
	return session.roles[player] or "Spectator"
end

function Lobby.participantCount(session: Session): number
	local count = 0
	for _ in session.roles do
		count += 1
	end
	return count
end

function Lobby.riderBot(session: Session): ("Front" | "Rear")?
	local hasFront = session.occupants.Front ~= nil
	local hasRear = session.occupants.Rear ~= nil
	if hasFront == hasRear then
		return nil
	end
	return if hasFront then "Rear" else "Front"
end

function Lobby.bothBots(session: Session): boolean
	return session.occupants.Front == nil and session.occupants.Rear == nil and Lobby.participantCount(session) > 0
end

function Lobby.joinRider(session: Session, player: PlayerKey): boolean
	local current = session.roles[player]
	if current == "Front" or current == "Rear" then
		return true
	end
	local target: Seat? = nil
	if session.occupants.Front == nil then
		target = "Front"
	elseif session.occupants.Rear == nil then
		target = "Rear"
	end
	if target == nil then
		return false
	end
	vacate(session, player)
	session.occupants[target] = player
	session.roles[player] = target
	return true
end

function Lobby.joinCat(session: Session, player: PlayerKey): boolean
	if session.roles[player] == "Cat" then
		return true
	end
	if session.occupants.Cat ~= nil then
		return false
	end
	vacate(session, player)
	session.occupants.Cat = player
	session.roles[player] = "Cat"
	if session.opponent == "CPU" then
		session.opponent = "Attacker"
	end
	return true
end

function Lobby.watch(session: Session, player: PlayerKey): boolean
	return vacate(session, player) ~= nil
end

function Lobby.remove(session: Session, player: PlayerKey)
	vacate(session, player)
end

function Lobby.swapSoloRider(session: Session, player: PlayerKey): boolean
	local role = session.roles[player]
	if role ~= "Front" and role ~= "Rear" then
		return false
	end
	if session.occupants.Front ~= nil and session.occupants.Rear ~= nil then
		return false
	end
	vacate(session, player)
	local target: Seat = if role == "Front" then "Rear" else "Front"
	session.occupants[target] = player
	session.roles[player] = target
	return true
end

function Lobby.nextOpponent(session: Session): Opponent
	local index = table.find(opponents, session.opponent) or 1
	local opponent = opponents[(index % #opponents) + 1]
	if opponent == "CPU" and session.occupants.Cat ~= nil then
		opponent = "Attacker"
	end
	session.opponent = opponent :: Opponent
	return session.opponent
end

function Lobby.roundOpponent(session: Session): Opponent
	if session.occupants.Cat == nil then
		return "CPU"
	end
	if session.opponent == "CPU" then
		return "Attacker"
	end
	return session.opponent
end

function Lobby.restartAllowed(session: Session, player: PlayerKey, status: string): boolean
	return session.roles[player] ~= nil and (status ~= "Running" or Lobby.participantCount(session) == 1)
end

function Lobby.replayMatch(mode: string, opponent: Opponent): (string, Opponent)
	if opponent == "CPU" then
		return "Hybrid", "Attacker"
	end
	return mode, opponent
end

function Lobby.liveMatch(mode: string, opponent: Opponent): (string, Opponent)
	if opponent == "CPU" then
		return mode, "Attacker"
	end
	return mode, opponent
end

function Lobby.toggleRotation(session: Session): number
	session.rotation = if session.rotation == 0 then 1 else 0
	return session.rotation
end

function Lobby.beginRound(session: Session)
	session.roundRotated = false
end

local function rotateSeats(session: Session)
	local front = session.occupants.Front
	local rear = session.occupants.Rear
	local cat = session.occupants.Cat
	session.occupants.Front = cat
	session.occupants.Rear = front
	session.occupants.Cat = rear
	for seat, player in session.occupants do
		if player ~= nil then
			session.roles[player] = seat
		end
	end
end

function Lobby.finishRound(session: Session): boolean
	if session.rotation == 0 or session.roundRotated or Lobby.participantCount(session) == 0 then
		return false
	end
	rotateSeats(session)
	if session.occupants.Cat ~= nil and session.opponent == "CPU" then
		session.opponent = "Attacker"
	end
	session.rotation = (session.rotation % 3) + 1
	session.roundRotated = true
	return true
end

return table.freeze(Lobby)
