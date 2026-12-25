--!strict
local Host = require("../src/client/RhythmHost")
local Menu = require("../src/client/RhythmMenu")
local padControl = require("../src/client/RhythmPad")
return function(test: (string, () -> ()) -> ())
	test("G-1 and G-2 share keyboard, gamepad and menu actions without stealing the preview", function()
		assert(Menu.keys.G == "StartG1Ride" and Menu.keys.ButtonX == Menu.keys.G, "G-1 3D shortcut")
		assert(Menu.keys.Nine == "StartG2Ride" and Menu.keys.ButtonY == Menu.keys.Nine, "G-2 3D shortcut")
		assert(Menu.keys.Eight == "PreviewG2" and not Menu.keys.ButtonA, "preview and ready are separate")
		assert(Menu.keys.Six == "StartG1" and Menu.keys.Seven == "StartG2", "2D shortcuts")
		local seen = {}
		for _, button in Menu.choices do
			local key = Menu.keys[button.key]
			assert(not seen[key] and Menu.actions[key] == button, "button and key disagree")
			seen[key] = true
			if button.pad then
				local icons: { [string]: string } =
					{ ButtonX = "□", ButtonY = "△", DPadLeft = "←", DPadRight = "→", ButtonL1 = "L1" }
				local icon = assert(icons[button.pad], "unknown shortcut")
				assert(Menu.title(button, true):find(icon, 1, true), "PlayStation label")
			end
		end
	end)
	test("Action menu keeps both old rides and offers either role on the first pad", function()
		local trial, port
		local host = Host(function()
			return true
		end, function(t, p)
			trial, port = t, p
		end)
		assert(Menu.keys.H == "StartG1X" and Menu.keys.DPadLeft == Menu.keys.H, "twin action shortcut")
		assert(Menu.keys.K == "StartG2X" and Menu.keys.DPadRight == Menu.keys.K, "shared action shortcut")
		assert(Menu.keys.U == "StartG2XRear" and Menu.keys.ButtonL1 == Menu.keys.U, "jump shortcut")
		for _, name in { "StartG1X", "StartG2X", "StartG2XRear" } do
			local choice = Menu.actions[name]
			assert(not host.menu(choice.mode, "human", "2d"), "action ride on a flat chart")
			assert(host.menu(choice.mode, "human", choice.view, false, choice.rearFirst), "menu rejected")
			assert(
				port.readyPad == (if choice.rearFirst then 2 else 1) and port.firstSide == port.readyPad,
				"incorrect role"
			)
			assert(trial.song == (if choice.mode == "G-1X" then "g1" else "g2"), "wrong tempo map")
			assert(trial.controllers[if choice.rearFirst then "Rear" else "Front"] == "human", "lost player")
			assert(trial.controllers[if choice.rearFirst then "Front" else "Rear"] == "cpu", "missing partner")
			port.active = false
			assert(host.menu(choice.mode, "human", choice.view, true, choice.rearFirst), "two pads rejected")
			assert(
				trial.controllers.Front == "human" and trial.controllers.Rear == "human",
				"second controller ignored"
			)
			port.active = false
		end
	end)
	test("The first pad or keyboard can play the spring seat with a CPU driver", function()
		local port
		local host = Host(function()
			return true
		end, function(_, p)
			port = p
		end)
		local trial = { variant = "G-2X", controllers = { Front = "cpu", Rear = "human" } }
		assert(host.invoke("arm", "spring", trial) and port.readyPad == 2 and port.firstSide == 2, "wrong arm seat")
		port.readyPad = nil
		local side, key = padControl("Gamepad1", "ButtonA", true, false, port.firstSide)
		assert(side == 2 and key == "A", "the first pad lost the assigned role after ready")
		side, key = padControl("Gamepad2", "DPadRight", false, false, port.firstSide)
		assert(side == 1 and key == "R", "pad 2 did not swap")
		side, key = padControl("Keyboard", "Space", true, false, port.firstSide)
		assert(side == 2 and key == "A", "keyboard should follow pad 1")
		assert(not padControl("Keyboard", "Space", true, true, port.firstSide), "text entry")
		assert(not padControl("Keyboard", "Space", false, false), "keyboard leaked into the original rides")
		assert(not padControl("Keyboard", "H", false, false, 1), "menu key leaked into the game")
	end)
	test("only the manual 3D rides select their songs on the standard route", function()
		local song
		local host = Host(function()
			return true
		end, function(trial, port)
			song = trial.song
			port.active = false
		end)
		assert(host.menu("G-2", "human", "3d", false) and song == "g2", "3D should select Paws")
		assert(host.menu("G-1", "human", "3d", false) and song == "g1", "3D should select the relay")
		assert(host.menu("G-2", "human") and song == nil, "G-2 comparison must stay fixed")
		assert(host.menu("G-1", "human") and song == nil, "G-1 comparison must stay fixed")
	end)
	test("the Studio menu locks the route before loading and never changes a CLI trial", function()
		local trial, port
		local ready = false
		local host = Host(function()
			return ready
		end, function(options, state)
			trial, port = options, state
		end)
		assert(host.cycle() == "standard", "advanced outside menu")
		ready = true
		for _, choice in { "boss", "cupboard", "shuffle", "continue", "standard" } do
			assert(host.cycle() == choice and host.view().selectedRoute == choice, "bad route cycle")
			assert(host.menu("G-2", "human", "3d", false), "launch blocked")
			assert(
				trial.song == "g2"
					and (trial.route or "standard") == choice
					and (trial.seed ~= nil) == (choice == "shuffle"),
				"wrong route"
			)
			assert(
				host.cycle() == choice and port.readyPad == 1 and trial.controllers.Rear == "cpu",
				"changed armed ride"
			)
			port.active = false
			assert(host.menu("G-1", "human", "3d", false), "G-1 3D launch blocked")
			assert(
				trial.song == "g1"
					and (trial.route or "standard") == choice
					and port.readyPad == 1
					and trial.controllers.Rear == "cpu",
				"G-1 route or partner"
			)
			port.active = false
			assert(host.menu("G-1", "human"), "independent launch blocked")
			assert(
				(trial.route or "standard") == choice and trial.song == (if choice == "standard" then nil else "g1"),
				"wrong G-1 song"
			)
			port.active = false
			assert(
				host.invoke("start", "test", { variant = "G-1", controllers = { Front = "cpu", Rear = "cpu" } }),
				"CLI blocked"
			)
			assert(not trial.route and not trial.song and port.presentation == "3d", "menu overrode CLI")
			port.active = false
		end
	end)
	test("the Studio framing preview never joins an armed, recorded or manual song", function()
		local port: any
		local available = false
		local host = Host(function()
			return available
		end, function(trial, current)
			port = current
			assert(trial.variant == "G-2", "preview chart")
		end)
		local trial = { variant = "G-2", controllers = { Front = "human", Rear = "cpu" }, preview = true }
		assert(not host.preview(), "only at the Studio menu")
		available = true
		assert(host.preview() and host.previewing(), "preview at the menu")
		assert(not host.menu("G-1", "human") and not host.invoke("arm", "a", trial), "one client surface")
		assert(not host.dispatch("A1", true) and not host.invoke("result", "a", nil), "no scoring or journal")
		assert(not host.dispatch("PreviewG2", true) and not host.preview(), "repeated press does not replace the scene")
		assert(not host.dispatch("PreviewG2", false) and not port.cancel, "release does not close the preview")
		assert(host.dispatch("StopRhythm", true) and port.cancel and not host.preview(), "finish teardown first")
		port.active = false
		assert(not host.previewing() and host.invoke("start", "a", trial), "back to a real trial")
		assert(not host.previewing() and not host.preview() and not host.dispatch("PreviewG2", true), "no override")
	end)
	test("Studio routes manual, armed and replay trials through the requested view before starting a clock", function()
		local port: any
		local host = Host(function()
			return true
		end, function(_, current)
			port = current
		end)
		assert(host.menu("G-2", "human") and port.presentation == "2d" and not port.readyPad, "original menu")
		port.active = false
		assert(
			host.menu("G-2", "human", "3d", false) and port.readyPad == 1 and port.controllers.Rear == "cpu",
			"one pad"
		)
		assert(not host.dispatch("StopRhythm", true), "external input cannot stop a player")
		host.stop()
		assert(port.cancel, "a local back action must also cancel loading")
		port.active = false
		assert(host.menu("G-2", "human", "3d", true) and port.controllers.Rear == "human", "two pads")
		port.active = false
		assert(
			host.menu("G-2", "agent", "3d", false) and not port.readyPad and port.controllers.Rear == "external",
			"both external"
		)
		port.active = false
		local trial: any = { variant = "G-2", controllers = { Front = "human", Rear = "agent" } }
		assert(
			host.invoke("arm", "duet", trial) and port.presentation == "3d" and port.readyPad == 1,
			"G-2 defaults to rails"
		)
		port.active = false
		trial.controllers = { Front = "recorded", Rear = "recorded" }
		trial.presentation = "2d"
		assert(host.invoke("start", "replay", trial) and port.presentation == "2d", "explicit replay view")
		port.active = false
		trial.presentation = "unknown"
		assert(not host.invoke("start", "bad", trial), "unknown presentation")
		trial.presentation = "3d"
		trial.variant = "G-1"
		assert(host.invoke("start", "other", trial) and port.presentation == "3d", "G-1 3D replay")
		port.active = false
		assert(
			host.menu("G-1", "human", "3d", true) and port.readyPad == 1 and port.controllers.Rear == "human",
			"G-1 pads"
		)
		port.active = false
		trial.variant = "Classic"
		assert(not host.invoke("start", "non-rhythm", trial), "invalid mode")
	end)
	test("rhythm accepts the jump-bound cross button but respects menus and other processed keys", function()
		local side, button = padControl("Gamepad1", "ButtonA", true, false)
		assert(side == 1 and button == "A", "DualShock cross was consumed by jumpAction")
		local second, direction = padControl("Gamepad2", "DPadLeft", false, false)
		assert(second == 2 and direction == "L", "second pad direction")
		assert(not padControl("Gamepad1", "ButtonA", true, true), "menu confirm must not start a song")
		assert(not padControl("Gamepad1", "DPadRight", true, false), "consumed direction")
		assert(not padControl("Gamepad1", "ButtonB", false, false), "unmapped button")
		assert(not padControl("Gamepad3", "ButtonA", false, false), "unassigned pad")
	end)
	test("arming a song waits for the first human pad and prevents other sessions from starting", function()
		local port: any
		local host = Host(function()
			return true
		end, function(_, current)
			port = current
		end)
		local trial = { variant = "G-2", controllers = { Front = "agent", Rear = "cpu" } }
		assert(not host.invoke("arm", "solo", trial), "cannot wait on an automated seat")
		trial.controllers.Rear = "human"
		assert(host.invoke("arm", "a", trial) and port.readyPad == 2, "wait for P2")
		assert(host.view().status == "WaitingForPad" and host.view().pad == 2, "waiting view")
		assert(host.invoke("result", "a", nil).status == "WaitingForPad", "don't time the song yet")
		assert(not host.invoke("start", "b", trial) and not host.dispatch("A2", true), "only physical input")
		assert(host.invoke("cancel", "a", nil) and port.cancel, "cancel while waiting")
		port.active = false
		trial.controllers.Front = "human"
		assert(host.invoke("arm", "b", trial) and port.readyPad == 1, "P1 takes priority")
		port.readyPad = nil
		assert(host.invoke("result", "b", nil).status == "Running", "play after confirmation")
	end)
	test("shared Studio client isolates manual seats and owns exactly one song", function()
		local port: any
		local available = false
		local host = Host(function()
			return available
		end, function(_, nextPort)
			port = nextPort
			port.send = function()
				return true
			end
			port.focus = { Front = "Steady", Rear = "Steady" }
		end)
		assert(not host.menu("G-1", "human"), "menu unavailable")
		available = true
		assert(host.menu("G-2", "human") and not host.menu("G-1", "agent"), "single song")
		assert(not host.dispatch("A1", true) and not host.dispatch("StopRhythm", true), "manual controls are local")
		port.active = false
		assert(host.menu("G-1", "agent") and host.dispatch("A2", true), "direct bridge")
		assert(not host.dispatch("Jump", true) and host.dispatch("StopRhythm", true), "mode-specific controls")
		assert(not host.dispatch("A2", true), "reject after cancel")
	end)
	test("Studio session dispatches only current agent choices and pages the accepted journal", function()
		local port: any
		local host = Host(function()
			return true
		end, function(_, nextPort)
			port = nextPort
			port.send = function()
				return true
			end
			port.focus = { Front = "Steady", Rear = "Steady" }
		end)
		local function invoke(op, key, data)
			return host.invoke(op, key, data)
		end
		local trial = { variant = "G-2", controllers = { Front = "agent", Rear = "human" } }
		assert(not invoke("start", "bad", {}) and invoke("start", "live", trial), "valid chart")
		assert(not invoke("start", "next", trial) and not invoke("cancel", "old", nil), "cannot steal session")
		assert(not host.dispatch("A1", true) and not host.dispatch("A2", true), "no injected button presses")
		assert(not host.dispatch("RhythmFocus", { id = "old", role = "Front", action = "Wait" }), "stale choice")
		assert(not host.dispatch("RhythmFocus", { id = "live", role = "Rear", action = "Wait" }), "human seat")
		assert(not host.dispatch("RhythmFocus", { id = "live", role = "Front", action = "Risk" }), "wrong choice")
		assert(host.dispatch("RhythmFocus", { id = "live", role = "Front", action = "Link" }), "agent seat")
		assert(port.focus.Front == "Link" and port.focus.Rear == "Steady", "only one policy changed")
		local rows = {}
		for i = 1, 75 do
			table.insert(rows, { at = i, action = "ADown", seat = "Rear" })
		end
		port.result = { acceptedInputs = rows, score = 100 }
		assert(
			invoke("result", "live", nil).status == "Running" and not invoke("inputs", "live", 1),
			"wait for teardown"
		)
		port.active = false
		assert(not invoke("inputs", "old", 1), "stale session")
		local finished = invoke("result", "live", nil)
		assert(
			finished.count == 75 and finished.result.acceptedInputs == nil and finished.result.score == 100,
			"summary"
		)
		assert(#invoke("inputs", "live", 1) == 64 and invoke("inputs", "live", 65)[11].at == 75, "page boundaries")
		assert(not host.dispatch("RhythmFocus", { id = "live", role = "Front", action = "Link" }), "finished session")
	end)
end
