--!strict
-- No chart dependency. The motor estimates travel time from the visible lane.
local R = require("./Rhythm")
local transport = require("./RhythmTransport")
export type Symbol = { id: number, x: number, key: string, gold: boolean }
type Edge = { at: number, action: string }
type Profile = { reaction: number, recheck: boolean? }

local function new(profile: Profile?, seed: number, clock: transport.Clock?)
	local seen: { [number]: boolean } = {}
	local queue: { Edge } = {}
	local heldDirection: string? = nil
	local function random()
		seed = seed * 16807 % 2147483647
		return seed / 2147483647
	end
	local function enqueue(time: number, action: string)
		local index = #queue + 1
		while index > 1 and queue[index - 1].at > time do
			index -= 1
		end
		table.insert(queue, index, { at = time, action = action })
	end
	local function plan(v: Symbol, now: number, focus: string)
		-- These are prototype motor priors, not measured human timing distributions.
		local reaction = if profile then profile.reaction else 0
		local target = if clock then clock.arrival(v.x, now) else now + (v.x - R.line) / R.scroll
		local required = if v.key == "u" then true else focus ~= "Wait"
		if not required then
			return
		end
		if focus == "Link" and not v.gold and v.key ~= "u" and random() < 0.25 then
			return
		end
		local scale = if focus == "Link" and v.gold then 0.08 elseif focus == "Steady" then 0.14 else 0.2
		local spread = math.max(0, reaction - 0.2) * scale
		local hit = math.max(now + reaction, target + (random() * 2 - 1) * spread)
		local key = v.key
		if key == "u" then
			enqueue(hit, (heldDirection or "A") .. "Up")
			heldDirection = nil
		elseif key == "x" or key == "d" then
			enqueue(hit, "ADown")
			if key == "x" then
				enqueue(hit + 0.035, "AUp")
			end
		else
			local dir = if key == "<" then "L" elseif key == ">" then "R" else key:upper()
			if heldDirection then
				enqueue(hit, heldDirection .. "Up")
			end
			enqueue(hit, dir .. "Down")
			if key == "L" or key == "R" then
				enqueue(hit + 0.035, dir .. "Up")
				heldDirection = nil
			else
				heldDirection = dir
			end
		end
	end
	return function(lane: { Symbol }, now: number, focus: string)
		for _, v in lane do
			if seen[v.id] or v.x < R.line then
				continue
			end
			seen[v.id] = true
			plan(v, now, focus)
		end
		local due = {}
		while queue[1] and queue[1].at <= now do
			local edge = table.remove(queue, 1)
			if edge then
				table.insert(due, edge.action)
			end
		end
		return due
	end
end
return new
