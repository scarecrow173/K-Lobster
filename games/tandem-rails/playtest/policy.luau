--!nonstrict

local laneActions = { [-1] = "PingLeft", [0] = "PingCenter", [1] = "PingRight" }
local destinations = { ["← 左"] = -1, ["↑ 中央"] = 0, ["→ 右"] = 1 }

return function(role, persona, offset, log)
	local cue, cueAt, previous, response, due
	return function(view, send)
		local now = view.elapsed
		local signal = if role == "Front" then laneActions[view.nextLane] else nil
		if role == "Front" and view.bonusLane ~= nil then
			local trust = if persona.recheck then 3 else 1
			local takeBonus = view.lives >= 3 and view.combo >= trust
			signal = laneActions[if takeBonus then view.bonusLane else view.nextLane]
		end
		if role == "Rear" and view.attack ~= "" then
			signal = if view.attack == "Tackle" then "PingJump" else "PingGuard"
		end
		if signal ~= cue then
			cue = signal
			cueAt = now + persona.cue + offset
		end
		if cue and cueAt and now >= cueAt then
			if role == "Front" and view.bonusLane ~= nil then
				log("choice", if cue == laneActions[view.bonusLane] then "bonus" else "safe")
			end
			send(cue)
			cueAt = nil
		end

		local ping = view.ping
		local countdown = ping:match(" (%d+%.%d+)$")
		local label = ping:gsub(" %d+%.%d+$", "")
		if label ~= previous then
			previous = label
			if label ~= "" then
				log("read", ping)
				response = label
				due = now + math.max(persona.reaction + offset, (tonumber(countdown) or 0) - 0.5)
			end
		end
		if not response or now < due then
			return
		end
		local action = response
		response = nil
		if persona.recheck and label ~= action then
			log("no-longer-visible", action)
		elseif role == "Front" then
			send(if action == "ジャンプ！" then "Jump" else "Guard")
		else
			local delta = destinations[action] - view.lane
			for _ = 1, math.abs(delta) do
				send(if delta < 0 then "Left" else "Right")
			end
		end
	end
end
