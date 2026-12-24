--!strict
-- Song-relative seconds. Keep absolute mixer time out of judgment math.
local Rhythm = { beat = 0.4, bar = 1.6, duration = 89.6, lead = 0.05, countIn = 3.2, line = 0.2, scroll = 0.46 }

Rhythm.horizon = (1 - Rhythm.line) / (Rhythm.scroll * Rhythm.beat)

function Rhythm.time(bar: number, eighth: number): number
	assert(bar % 1 == 0 and eighth % 1 == 0 and eighth >= 0 and eighth < 8, "invalid bar or eighth index")
	return ((bar - 1) * 8 + eighth) / 5
end

function Rhythm.position(slot: number, song: number): number
	return Rhythm.line + (slot / 5 - song) * Rhythm.scroll
end

function Rhythm.visible(x: number): boolean
	return x > 0.08 and x < 1
end

function Rhythm.judge(input: number, target: number)
	local delta = (input - target) * 1000
	local distance = math.abs(delta)
	if distance <= 30 + 1e-7 then
		return "PERFECT", 100, delta
	end
	if distance <= 65 + 1e-7 then
		return "GREAT", 70, delta
	end
	if distance <= 100 + 1e-7 then
		return "GOOD", 40, delta
	end
	return "MISS", 0, delta
end

function Rhythm.sync(a: number?, b: number?, target: number): (boolean, string?)
	if a == nil or b == nil then
		return false, "missing"
	end
	local _, pa = Rhythm.judge(a, target)
	local _, pb = Rhythm.judge(b, target)
	if pa < 70 or pb < 70 then
		return false, "grade"
	end
	if math.abs(a - b) > 0.040000001 then
		return false, "spread"
	end
	return true, nil
end

-- Conditional accents may move forward; authored backing cues must never move.
function Rhythm.plan(now: number, target: number, impact: number, rate: number, grid: number?): (number?, number)
	assert(impact >= 0 and rate > 0 and target == target, "invalid impact, rate or target")
	local attack = impact / rate
	local earliest = now + Rhythm.lead + attack
	if target < earliest - 1e-9 then
		if not grid then
			return nil, target
		end
		assert(grid > 0, "expected positive grid")
		target = math.ceil(earliest / grid - 1e-9) * grid
	end
	return target - attack, target
end

return table.freeze(Rhythm)
