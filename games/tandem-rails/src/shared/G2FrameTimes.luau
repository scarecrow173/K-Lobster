--!strict
-- Elapsed render intervals, never a timing source for the game.
local Transport = require("./RhythmTransport")
local function summary(values: { number })
	local n = #values
	if n == 0 then
		return nil
	end
	table.sort(values)
	local function ms(seconds: number)
		return math.round(seconds * 100000) / 100
	end
	return {
		frames = n,
		medianMs = ms((values[math.ceil(n / 2)] + values[math.floor(n / 2) + 1]) * 0.5),
		p95Ms = ms(values[math.ceil(n * 0.95)]),
		maxMs = ms(values[n]),
	}
end

return function(transport: Transport.Clock?)
	local clock = transport or Transport(nil)
	local section: { number } = {}
	local song: { number } = {}
	local climb: { number } = {}
	local drop: { number } = {}
	local burst: { number } = {}
	local detour: { number } = {}
	local rejoin: { number } = {}
	local insert = if clock.track then clock.track.legs[2] else nil
	local resume = if insert then clock.track.legs[3].beat else nil
	local count, since = 0, -math.huge
	local first, last = clock.time(128), clock.time(132)
	local function record(t: number, dt: number, awards: number)
		if t >= 0 and t < clock.duration then
			table.insert(song, dt)
			if insert and t >= insert.seconds and t < insert.finish then
				table.insert(detour, dt)
			elseif insert and resume and t >= insert.finish and t < clock.time(resume + 4) then
				table.insert(rejoin, dt)
			end
			local id = clock.section(t).id
			if id == "Climb" then
				table.insert(climb, dt)
			elseif id == "Drop" then
				table.insert(drop, dt)
			end
		end
		if awards > count then
			since, count = t, awards
		end
		-- Decimal timestamps and beat multiples may differ by one floating point unit.
		if t >= first - 1e-9 and t < last - 1e-9 then
			table.insert(section, dt)
		end
		if clock.at(t) - clock.at(since) < 2 - 1e-9 then
			table.insert(burst, dt)
		end
	end
	return {
		record = record,
		summary = function()
			return {
				song = summary(song),
				climb = summary(climb),
				drop = summary(drop),
				bar33 = summary(section),
				burst = summary(burst),
				detour = summary(detour),
				rejoin = summary(rejoin),
			}
		end,
	}
end
