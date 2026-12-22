--!strict

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")

local replicatedStorage = { Shared = { Round = "../src/shared/Round", SeatDecisions = "../src/shared/SeatDecisions" } }
local httpService = {}
function httpService:JSONDecode(text: string)
	return serde.decode("json", text)
end
local gameService = {}
function gameService:GetService(name: string)
	if name == "ReplicatedStorage" then
		return replicatedStorage
	end
	if name == "HttpService" then
		return httpService
	end
	return nil
end

local function localRequire(target: string)
	return require(target)
end

local source = fs.readFile("games/tandem-rails/src/server/LiveMatch.luau")
local chunk = luau.load(source, {
	debugName = "LiveMatch",
	environment = {
		game = gameService,
		require = localRequire,
	},
})
local LiveMatch = chunk()

local function nearly(actual: number, expected: number, message: string)
	assert(math.abs(actual - expected) < 0.04, `{message}: expected {expected}, got {actual}`)
end

local matchId = 0
local function submit(seat: string, inputs: { any }, deadline: number?, label: string?): (boolean, string?)
	return LiveMatch.submitAction(
		seat,
		serde.encode(
			"json",
			{ matchId = matchId, inputs = inputs, deadline = deadline, label = label or `{seat} {deadline}` }
		)
	)
end

local function containsKey(value: unknown, key: string): boolean
	if type(value) ~= "table" then
		return false
	end
	if (value :: any)[key] ~= nil then
		return true
	end
	for _, child in value :: any do
		if containsKey(child, key) then
			return true
		end
	end
	return false
end

-- Keys that are present on every poll. Row cues, return times, offers and
-- countdowns appear only while their situation is visible, so they stay optional.
local SEAT_REQUIRED = {
	Front = {
		"timeToImpact",
		"jumpDuration",
		"guardDuration",
		"pingId",
		"pingText",
		"decision",
		"lane",
		"elapsed",
		"status",
	},
	Rear = {
		"attack",
		"timeToImpact",
		"catLane",
		"trapLane",
		"trapAt",
		"pingId",
		"pingText",
		"lane",
		"elapsed",
		"status",
	},
	Cat = {
		"catActions",
		"catLane",
		"catEnergy",
		"catCooldown",
		"lane",
		"lanePosition",
		"jumping",
		"guarding",
		"elapsed",
		"status",
	},
}
local SEAT_FORBIDDEN = {
	Front = { "catLane", "catEnergy", "catCooldown", "trapLane", "attack", "catActions", "rows", "pings" },
	Rear = {
		"nextLane",
		"nextRowAt",
		"returnAt",
		"catEnergy",
		"catCooldown",
		"catActions",
		"rows",
		"pings",
		"jumpDuration",
	},
	Cat = {
		"decision",
		"offers",
		"pingId",
		"pingText",
		"score",
		"combo",
		"course",
		"level",
		"segment",
		"coins",
		"rows",
		"pings",
	},
}

local function assertSeatSnapshots(packet: any)
	assert(type(packet.seats) == "table", "poll exposes per-seat snapshots")
	for seat, required in SEAT_REQUIRED do
		local view = packet.seats[seat]
		assert(type(view) == "table", `{seat} snapshot is present`)
		for _, key in required do
			assert(view[key] ~= nil, `{seat} snapshot lacks {key}`)
		end
		for _, key in SEAT_FORBIDDEN[seat] do
			assert(not containsKey(view, key), `{seat} snapshot leaks {key}`)
		end
	end
end

-- Paused clock: one fixed tick per poll, frozen without polls.
local state = LiveMatch.start("Classic", "HybridCat")
assert(LiveMatch.status(state) == "connecting", "a new live match starts connecting")
local first = LiveMatch.pendingQuestions(state, false)
assert(first.active == true and first.roundStatus == "Running", "a started live match is active")
matchId = first.matchId
assertSeatSnapshots(first)
nearly(first.elapsed, 1 / 30, "the first paused poll advances exactly one tick")
local second = LiveMatch.pendingQuestions(state, false)
nearly(second.elapsed, 2 / 30, "each paused poll advances exactly one tick")
nearly(state.elapsed, 2 / 30, "poll ticking matches round time")
LiveMatch.step(state, 0.5)
nearly(state.elapsed, 2 / 30, "an unarmed paused match ignores the heartbeat")
assertSeatSnapshots(second)

-- Validation: malformed submissions are rejected without scheduling inputs.
assert(not LiveMatch.submitAction("Cat", "not json"), "non-JSON input payloads are rejected")
assert(not LiveMatch.submitAction("Spectator", serde.encode("json", { inputs = {} })), "unknown seats are rejected")
assert(
	not LiveMatch.submitAction("Cat", serde.encode("json", { inputs = { { at = 1, action = "GoLeft" } } })),
	"rider actions are rejected for the cat seat"
)
assert(
	not LiveMatch.submitAction("Rear", serde.encode("json", { inputs = { { at = 1, action = "Jump" } } })),
	"front defenses are rejected for the rear seat"
)
assert(
	not LiveMatch.submitAction("Front", serde.encode("json", { inputs = { { at = 1, action = "CatTackle" } } })),
	"cat actions are rejected for rider seats"
)
assert(
	not LiveMatch.submitAction("Cat", serde.encode("json", { inputs = { { at = 1, action = "CatFly" } } })),
	"unknown cat actions are rejected"
)
assert(
	not LiveMatch.submitAction("Rear", serde.encode("json", { inputs = { { at = "soon", action = "Left" } } })),
	"inputs without finite times are rejected"
)
assert(
	not LiveMatch.submitAction("Rear", serde.encode("json", { deadline = 1 })),
	"payloads without inputs are rejected"
)

-- Scripted three-seat coordination through primitive input batches.
local accepted, reason
local function mustSubmit(seat: string, inputs: { any }, deadline: number?)
	accepted, reason = submit(seat, inputs, deadline)
	assert(accepted, `valid {seat} inputs were rejected: {tostring(reason)}`)
end

local observed: { [string]: boolean } = {}
local tackled = false
local warned = false
local defended = false
local signaled = false
local steered = false
local guard = 0
while state.status == "Running" and state.elapsed + 1e-6 < 3.4 do
	guard += 1
	assert(guard < 400, "live mock exceeded its simulation budget")
	local packet = LiveMatch.pendingQuestions(state, false)
	local elapsed = packet.elapsed
	local cat = packet.seats.Cat
	local rear = packet.seats.Rear
	local front = packet.seats.Front
	if not tackled and elapsed >= 1 and table.find(cat.catActions, "CatTackle") ~= nil then
		mustSubmit("Cat", { { at = elapsed + 0.2, action = "CatTackle" } }, elapsed + 0.2)
		tackled = true
	end
	if not warned and rear.attack == "Tackle" then
		mustSubmit("Rear", { { at = elapsed + 0.24, action = "PingJump" } }, elapsed + 0.24)
		warned = true
	end
	if not defended and string.find(tostring(front.pingText), "ジャンプ", 1, true) ~= nil then
		-- The rider contract times the defense on impact: JumpLate in seat_protocol
		-- becomes a bare Jump input delayed to cover the impact window.
		local delay = math.max(0.22, (front.timeToImpact or 0) - 0.4)
		mustSubmit("Front", { { at = elapsed + delay, action = "Jump" } }, elapsed + 0.22)
		defended = true
	end
	if not signaled and front.nextLane ~= nil and front.nextRowAt ~= nil and front.nextRowAt - elapsed <= 2 then
		local lane = front.nextLane
		local ping = if lane < 0 then "PingLeft" elseif lane > 0 then "PingRight" else "PingCenter"
		mustSubmit("Front", { { at = elapsed + 0.22, action = ping } }, elapsed + 0.22)
		signaled = true
	end
	if not steered and string.find(tostring(rear.pingText), "右", 1, true) ~= nil then
		local delta = 1 - rear.lane
		local inputs = {}
		for index = 0, math.abs(delta) - 1 do
			table.insert(inputs, { at = elapsed + 0.24 + index * 0.15, action = if delta > 0 then "Right" else "Left" })
		end
		if #inputs > 0 then
			mustSubmit("Rear", inputs, elapsed + 0.24)
		end
		steered = true
	end
	if state.pings.Front.text == "ジャンプ！" then
		observed.jumpWarning = true
	end
	if state.pings.Rear.text == "→ 右" then
		observed.rightSignal = true
	end
	if state.jumpUntil > state.elapsed then
		observed.jumpActive = true
	end
	if state.lane == 1 then
		observed.movedRight = true
	end
end
assert(LiveMatch.status(state) == "live", "accepted input batches mark the match live")
assert(tackled and state.attackKind == "Tackle", "the cat input batch schedules the cat attack")
assert(state.attackResolved, "the round reaches and resolves the cat attack")
assert(observed.jumpWarning == true, "the Rear seat warns Front through primitive inputs")
assert(observed.jumpActive == true, "the Front seat defends through primitive inputs")
assert(observed.rightSignal == true, "the Front seat signals the visible lane")
assert(observed.movedRight == true, "the Rear seat steers through primitive inputs")
assert(state.lives == 5, "the coordinated seats avoid the first attack and row")

-- Course mode: preference and choice inputs lock a course.
local course = LiveMatch.start("Hybrid", "HybridCat")
course.lives = 99
local chose = false
guard = 0
while course.status == "Running" and course.elapsed + 1e-6 < 15.2 do
	guard += 1
	assert(guard < 1200, "course mock exceeded its simulation budget")
	local packet = LiveMatch.pendingQuestions(course, false)
	matchId = packet.matchId
	local front = packet.seats.Front
	if not chose and (front.decision or 0) > 0 and (front.decisionEndsIn or 99) <= 2.8 then
		mustSubmit("Rear", { { at = packet.elapsed + 0.24, action = "PreferSteady" } }, packet.elapsed + 0.24)
		mustSubmit("Front", { { at = packet.elapsed + 0.22, action = "ChooseSteady" } }, packet.elapsed + 0.22)
		chose = true
	end
end
assert(LiveMatch.status(course) == "live", "course-mode live play remains healthy")
assert(#course.history >= 1, "live Front/Rear primitive inputs lock a course choice")

-- Realtime clock: the heartbeat steps the round and expired decisions are rejected.
local realtime = LiveMatch.start("Classic", "Attacker")
local armed = LiveMatch.pendingQuestions(realtime, true)
assert(not submit("Cat", { { at = 1, action = "CatTackle" } }, 1, "stale"), "reject inputs for an older round")
matchId = armed.matchId
assert(armed.realtime == true, "the first realtime poll arms the match clock")
assert(LiveMatch.status(realtime) == "live", "arming a realtime match marks it live")
LiveMatch.step(realtime, 0.5)
assert(realtime.elapsed > 0.4, "a realtime match follows the heartbeat")
local lateDeadline = realtime.elapsed - 0.1
local expiredAccepted, expiredReason =
	submit("Cat", { { at = realtime.elapsed + 0.2, action = "CatTackle" } }, lateDeadline, "late tackle")
assert(
	not expiredAccepted and expiredReason == "decision deadline expired",
	"a batch past its decision deadline is rejected"
)
local packetAfter = LiveMatch.pendingQuestions(realtime, true)
assert(packetAfter.expired[#packetAfter.expired] == "late tackle", "expired decisions are reported with their label")
assert(realtime.attackKind == "", "an expired cat decision cannot reach the round")
local okFuture =
	submit("Cat", { { at = realtime.elapsed + 0.2, action = "CatTackle" } }, realtime.elapsed + 0.2, "armed tackle")
assert(
	not submit("Cat", { { at = realtime.elapsed + 0.2, action = "CatTackle" } }, realtime.elapsed + 0.2, "armed tackle"),
	"reject repeated decisions"
)
assert(okFuture, "a decision inside its deadline is accepted in realtime")
for _ = 1, 30 do
	LiveMatch.step(realtime, 1 / 30)
end
assert(realtime.attackKind == "Tackle", "realtime inputs apply at their scheduled round time")

-- CPU opponents are not controlled cats and never pause for a driver.
local invalid = LiveMatch.start("Classic", "CPU")
assert(LiveMatch.status(invalid) == "failed", "an inert CPU opponent is not a controlled live cat")
LiveMatch.step(invalid, 0.1)
assert(invalid.elapsed > 0.09, "a failed live match does not stay paused for a driver")

print("livemock ok: driver-polled snapshots, primitive input validation, deadline expiry, paused and realtime clocks")
