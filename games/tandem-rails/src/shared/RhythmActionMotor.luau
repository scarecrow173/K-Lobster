--!strict
-- Work from the same visible props and car motion as a pad player. In
-- particular, the arch has no good lane until we have seen the takeoff.
local Action = require("./RhythmActionRound")
type Scene = Action.Scene
return function(split: boolean, side: number, reaction: number?)
	local touched: { [number]: boolean } = {}
	local firstSeen: { [number]: number } = {}
	local held: string? = nil
	local release = 0
	local function update(scene: Scene, now: number, beat: number, focus: string): { string }
		local edges = {}
		if held and beat >= release then
			table.insert(edges, held .. "Up")
			held = nil
		end
		if held or focus == "Wait" then
			return edges
		end
		local function press(id: number, key: string, duration: number)
			touched[id] = true
			held, release = key, beat + duration
			table.insert(edges, key .. "Down")
		end
		local car = scene.cars[if split then side else 1]
		for _, prop in scene.obstacles do
			local id, d, k = prop.id, prop.distance, prop.kind
			if touched[id] or (split and prop.side ~= side) then
				continue
			end
			firstSeen[id] = firstSeen[id] or now
			if reaction and now - firstSeen[id] < reaction then
				continue
			end
			if split then
				if k == "rocker" then
					if focus == "Link" and d <= 0.52 then
						press(id, "A", 0.16)
					end
				elseif d <= 1.02 then
					if not car.airborne then
						press(id, "A", 0.16)
					end
				end
			elseif side == 1 then
				if d > 1.44 then
					continue
				end
				local target = 0
				if k == "crate" then
					target = -prop.lane
				elseif k == "ramp" then
					target = if focus == "Link" then prop.lane else -prop.lane
				elseif k == "arch" then
					target = if car.boosted then -prop.lane else prop.lane
				end
				if target ~= 0 then
					if target * car.x < 0.72 then
						press(id, if target < 0 then "L" else "R", 0.18)
					else
						touched[id] = true
					end
				end
			elseif k == "ramp" then
				if focus == "Steady" then
					if d <= 0.26 then
						press(id, "A", 0.14)
					end
				elseif d <= 1.05 and not car.airborne then
					press(id, "A", d + 0.14)
				end
			elseif k == "arch" then
				if d <= 0.46 and car.boosted then
					press(id, "A", d + 1.15)
				end
			elseif (k == "spool" or k == "paw") and d <= 1.18 and not car.airborne then
				press(id, "A", 0.18)
			end
			if held then
				break
			end
		end
		return edges
	end
	return update
end
