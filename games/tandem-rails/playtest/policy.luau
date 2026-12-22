--!nonstrict

local laneActions = { [-1] = "PingLeft", [0] = "PingCenter", [1] = "PingRight" }
local destinations = { ["← 左"] = -1, ["↑ 中央"] = 0, ["→ 右"] = 1 }

local function courseChoice(view, persona, lostLife)
	if persona.courseStrategy then
		return persona.courseStrategy
	end
	if view.lives <= 3 or (lostLife and view.lives < 5) then
		return "Recover"
	end
	if view.preference == "Recover" then
		return "Recover"
	end
	if view.preference == "Steady" or (persona.recheck and (view.combo < 6 or view.level >= 4)) then
		return "Steady"
	end
	return "Risk"
end

return function(role, persona, offset, log)
	if role == "Cat" then
		local nextAt = 0
		return function(view, send)
			if view.elapsed < nextAt then
				return
			end
			nextAt = view.elapsed + math.max(0, persona.reaction + offset)
			local move = if view.lane < view.catLane then "CatLeft" else "CatRight"
			if view.lane ~= view.catLane and table.find(view.catActions, move) then
				send(move)
				return
			end
			for _, action in { "CatTackle", "CatPunch", "CatDash", "CatTrap" } do
				if table.find(view.catActions, action) then
					send(action)
					return
				end
			end
		end
	end
	local cue, cueAt, previous, response, due
	local segment, decision, voteAt, lives, lostLife = 0, 0, nil, nil, false
	return function(view, send)
		local now = view.elapsed
		if view.segment and view.segment > segment then
			segment = view.segment
			log("course", view.course)
			log("level", view.level)
			lostLife = false
		end
		if lives and view.lives < lives then
			lostLife = true
		end
		lives = view.lives
		if view.decision and view.decision > 0 then
			if decision ~= view.decision then
				decision = view.decision
				voteAt = now + persona.cue + offset + (if role == "Front" then 1.2 else 0)
				cue, cueAt, previous, response = nil, nil, nil, nil
			end
			if voteAt and now >= voteAt then
				local choice = courseChoice(view, persona, lostLife)
				log("partnerVote", if role == "Front" then view.preference else choice)
				send((if role == "Front" then "Choose" else "Prefer") .. choice)
				voteAt = nil
			end
			return
		end
		local signal = if role == "Front" then laneActions[view.nextLane] else nil
		local choice
		if role == "Front" and view.bonusLane ~= nil then
			local trust = if persona.recheck then 3 else 1
			choice = persona.routeStrategy
			if not choice then
				choice = if view.recoveryLane ~= nil then "heal" elseif view.combo >= trust then "bonus" else "safe"
			end
			if choice == "heal" then
				signal = laneActions[view.recoveryLane]
			elseif choice == "bonus" then
				signal = laneActions[view.bonusLane]
			end
		end
		if role == "Rear" and view.attack ~= "" then
			signal = if view.attack == "Tackle" then "PingJump" else "PingGuard"
		end
		if signal ~= cue then
			cue = signal
			cueAt = now + persona.cue + offset
		end
		if cue and cueAt and now >= cueAt then
			if choice then
				log("choice", choice)
			elseif role == "Front" and view.returnAt then
				log("returnCue", view.returnAt - now)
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
