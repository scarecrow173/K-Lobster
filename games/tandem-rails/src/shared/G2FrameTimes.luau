--!strict
-- Elapsed render intervals, never a timing source for the game.
local R = require("./Rhythm")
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

return function()
	local section: { number } = {}
	local burst: { number } = {}
	local count, since = 0, -math.huge
	local first, last = R.time(33, 0), R.time(34, 0)
	local function record(t: number, dt: number, awards: number)
		if awards > count then
			since, count = t, awards
		end
		if t >= first and t < last then
			table.insert(section, dt)
		end
		if t - since < 2 * R.beat then
			table.insert(burst, dt)
		end
	end
	return {
		record = record,
		summary = function()
			return { bar33 = summary(section), burst = summary(burst) }
		end,
	}
end
