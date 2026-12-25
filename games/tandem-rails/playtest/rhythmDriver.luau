--!nonstrict
local serde = require("@lune/serde")
local io = require("@lune/stdio")
local R = require("../src/shared/Rhythm")
local ActionMap = require("../src/shared/RhythmActionCourse")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")
local trial = serde.decode("json", io.readLine())
local actionSong = ActionMap.songs[trial.variant]
local Session = if actionSong
	then require("../src/shared/RhythmActionSession")
	else require("../src/shared/RhythmSession")
if trial.planOnly then
	local transport = require("../src/shared/RhythmTransport")
	local chart = require("../src/shared/RhythmChart")
	local ok, clock = pcall(transport, trial.song or actionSong, trial.route, trial.seed)
	local result = if ok
		then {
			duration = clock.duration,
			chart = if actionSong then ActionMap.revisions[trial.variant] else chart.revision(trial.song),
			beats = clock.beats,
			route = if clock.track then clock.track.route else nil,
			layout = if clock.track then clock.track.layout else nil,
		}
		else { error = tostring(clock) }
	print(serde.encode("json", { result = result }))
	return
end
if trial.validateOnly then
	local valid, err = pcall(Session, Bus, Journal, trial)
	print(serde.encode("json", { result = { valid = valid, error = if valid then nil else tostring(err) } }))
	return
end
local session = Session(Bus, Journal, trial)
local hz = 120
local clock = session.round.clock
local nextBeat = 0
local endTick = math.round(clock.duration * hz)
for tick = -math.round(R.countIn * hz), endTick + hz / 2 do
	local t = tick / hz
	-- Resolve on the first simulation tick at or beyond the authored beat.
	if nextBeat < clock.beats and tick >= math.ceil(clock.time(nextBeat) * hz - 1e-7) then
		nextBeat += 32
		for _, role in { "Front", "Rear" } do
			if trial.controllers[role] == "agent" then
				print(serde.encode("json", { role = role, view = session.view(t) }))
				session.focus[role] = io.readLine():gsub("%s+$", "")
			end
		end
	end
	session.step(t)
end
print(serde.encode("json", { result = session.result() }))
