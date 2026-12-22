--!nonstrict

return function(role, persona, offset, policy, token, allowSolo)
	local storage = game:GetService("ReplicatedStorage")
	local bridge = storage.__K_LOBSTER_AGENT
	local view = storage.TandemView
	local initial = view:Invoke()
	assert(initial.role == role and (allowSolo or not initial.solo) and initial.status ~= "Running", "wrong seat")
	local previous = storage:FindFirstChild("PlayLog")
	if previous then
		assert(previous.Value ~= "", "already armed")
		previous:Destroy()
	end
	local output = Instance.new("StringValue")
	output.Name = "PlayLog"
	output:SetAttribute("Trial", token)
	output.Parent = storage
	local events = {}
	local now = 0
	local function log(kind, value)
		table.insert(events, { at = now, kind = kind, value = value })
	end
	local function send(action)
		assert(bridge:Invoke("dispatch", action, true), action)
		assert(bridge:Invoke("dispatch", action, false), action)
		log("input", action)
	end
	local decide = policy(role, persona, offset, log)
	local last, lives
	local connection
	connection = game:GetService("RunService").Heartbeat:Connect(function()
		local v = view:Invoke()
		if role == "Front" and v.ping ~= "" and not v.ping:match("%d$") and v.status == "Running" then
			return
		end
		if not last and v.status ~= "Running" then
			return
		end
		if v.elapsed == last and v.status == "Running" then
			return
		end
		local ok, problem = pcall(function()
			assert((allowSolo or not v.solo) and v.role == role, "seat changed")
			assert(if last then v.elapsed >= last else v.elapsed < 1, "missed start or restart")
			if not last then
				output:SetAttribute("Started", true)
			end
			now = v.elapsed
			last = now
			bridge:Invoke("observe")
			if lives and lives > v.lives then
				log("damage", lives - v.lives)
			elseif lives and lives < v.lives then
				log("heal", v.lives - lives)
			end
			lives = v.lives
			if v.status == "Running" then
				decide(v, send)
			end
		end)
		if not ok or v.status ~= "Running" then
			connection:Disconnect()
			output.Value = game:GetService("HttpService"):JSONEncode({
				player = game:GetService("Players").LocalPlayer.Name,
				result = v,
				events = events,
				error = if ok then nil else tostring(problem),
			})
		end
	end)
	return game:GetService("Players").LocalPlayer.Name
end
