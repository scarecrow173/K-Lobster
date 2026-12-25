--!strict
-- One shared view. The Studio test runner owns only sessions it started.
local allowed = { human = true, agent = true, cpu = true, ["fixed-policy"] = true, recorded = true }
local routes = { "standard", "boss", "cupboard", "shuffle", "continue" }
local rides: { [string]: string } = { ["G-1X"] = "g1", ["G-2X"] = "g2" }
local function new(available: () -> boolean, start: (any, any) -> ())
	local port: any = {}
	local selected = 1
	local function cycle()
		if not port.active and available() then
			selected = selected % #routes + 1
		end
		return routes[selected]
	end
	local function launch(trial: any, id: string?, readyPad: number?, preview: boolean?)
		local ride = rides[trial.variant]
		if port.active or not available() or (not ride and trial.variant ~= "G-1" and trial.variant ~= "G-2") then
			return false
		end
		local presentation = trial.presentation
		if presentation == nil then
			presentation = "3d"
		end
		if ride and (presentation ~= "3d" or (trial.song and trial.song ~= ride and trial.song ~= "common")) then
			return false
		end
		if presentation ~= "2d" and presentation ~= "3d" then
			return false
		end
		-- The menu can put the first physical pad in either role. Retain
		-- the assignment after the initial Ready input has been consumed.
		local firstSide = if ride
			then readyPad or (if trial.controllers.Rear == "human" and trial.controllers.Front ~= "human" then 2 else 1)
			else nil
		port = {
			firstSide = firstSide,
			presentation = presentation,
			id = id,
			active = true,
			controllers = trial.controllers,
			readyPad = readyPad,
			preview = preview,
		}
		start(trial, port)
		return true
	end
	local function preview()
		return launch({ variant = "G-2", controllers = { Front = "human", Rear = "cpu" } }, nil, nil, true)
	end
	local function menu(mode: string, source: string, presentation: string?, secondPad: boolean?, rearFirst: boolean?)
		local controller = if source == "agent" then "external" else "human"
		local waitForPad = presentation == "3d" and controller == "human"
		local rear = if waitForPad and not secondPad then "cpu" else controller
		local swap = mode == "G-2X" and waitForPad and rearFirst == true
		-- Retain the original two-pad exercises on the standard menu.
		local route = if routes[selected] == "standard" then nil else routes[selected]
		local song = rides[mode]
			or (if presentation == "3d" or route then (if mode == "G-2" then "g2" else "g1") else nil)
		return launch({
			variant = mode,
			song = song,
			route = route,
			seed = if route == "shuffle" then math.random(1, 2147483646) else nil,
			presentation = presentation or "2d",
			controllers = if swap then { Front = rear, Rear = controller } else { Front = controller, Rear = rear },
		}, nil, if swap then 2 elseif waitForPad then 1 else nil)
	end
	local function invoke(op: string, id: string, data: any)
		if type(id) ~= "string" or id == "" then
			return false
		end
		if op == "start" or op == "arm" then
			if
				type(data) ~= "table"
				or type(data.controllers) ~= "table"
				or not allowed[data.controllers.Front]
				or not allowed[data.controllers.Rear]
				or data.controllers.Cat
			then
				return false
			end
			if op == "arm" then
				for side, role in { "Front", "Rear" } do
					if data.controllers[role] == "human" then
						return launch(data, id, side)
					end
				end
				return false
			end
			return launch(data, id, nil)
		end
		if id ~= port.id then
			return false
		end
		if op == "cancel" and port.active then
			port.cancel = true
			return true
		end
		if op == "result" then
			if port.active then
				return { status = if port.readyPad then "WaitingForPad" else "Running" }
			end
			if port.error or not port.result then
				return { status = "Stopped", error = port.error or "missing result" }
			end
			local summary = table.clone(port.result)
			summary.acceptedInputs = nil
			return { status = "Finished", result = summary, count = #port.result.acceptedInputs }
		end
		if
			op == "inputs"
			and not port.active
			and port.result
			and type(data) == "number"
			and data >= 1
			and data % 1 == 0
		then
			local rows = port.result.acceptedInputs
			return table.move(rows, data, math.min(data + 63, #rows), 1, {})
		end
		return false
	end
	local function dispatch(name: string, value: any)
		if not port.active or port.cancel then
			return false
		end
		if port.preview then
			if name == "StopRhythm" and value == true then
				port.cancel = true
				return true
			end
			return false
		end
		if
			name == "RhythmFocus"
			and port.focus
			and type(value) == "table"
			and value.id == port.id
			and port.id
			and port.controllers[value.role] == "agent"
			and (value.action == "Steady" or value.action == "Link" or value.action == "Wait")
		then
			port.focus[value.role] = value.action
			return true
		end
		if port.id or port.controllers.Front ~= "external" or type(value) ~= "boolean" then
			return false
		end
		if name == "StopRhythm" and value then
			port.cancel = true
			return true
		end
		local control, seat = name:match("^([ALR])([12])$")
		if seat and port.send then
			return port.send(tonumber(seat), control, value)
		end
		return false
	end
	local function view()
		if port.active and port.readyPad then
			return { status = "WaitingForPad", pad = port.readyPad }
		end
		if port.active and port.view then
			return port.view()
		end
		return {
			status = if port.active then (if port.result then "Finishing" else "Loading") else "Idle",
			selectedRoute = if not port.active then routes[selected] else nil,
		}
	end
	return {
		active = function(): boolean
			return port.active == true
		end,
		previewing = function(): boolean
			return port.active == true and port.preview == true
		end,
		stop = function()
			if port.active then
				port.cancel = true
			end
		end,
		preview = preview,
		menu = menu,
		cycle = cycle,
		invoke = invoke,
		dispatch = dispatch,
		view = view,
	}
end
return new
