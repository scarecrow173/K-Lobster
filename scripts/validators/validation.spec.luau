--!strict

local roblox = require("@lune/roblox")
local reporter = require("./reporter")
local model = require("./datamodel_gimmicks")
local events = require("./event_schema")

type Test = (string, () -> ()) -> ()

local function capture()
	local messages = {}
	local report = reporter.new(function(message)
		table.insert(messages, message)
	end)
	return messages, report
end

return function(test: Test)
	test("round-tripped model validates tags, attributes and instance paths", function()
		local map = roblox.Instance.new("Folder")
		map.Name = "Market"
		local door = roblox.Instance.new("Part")
		door.Name = "Door"
		door.Parent = map
		door:AddTag("InteractableGimmick")
		door:SetAttribute("PromptText", "Open")
		door:SetAttribute("CooldownSeconds", 0)
		local decoded = roblox.deserializeModel(roblox.serializeModel({ map }))[1]
		local messages, report = capture()
		model.inspect(decoded, "market.rbxm", report)
		assert(#messages == 0, "Valid door rejected")
		local part = decoded:FindFirstChild("Door")
		part:SetAttribute("PromptText", nil)
		model.inspect(decoded, "market.rbxm", report)
		assert(
			#messages == 1
				and messages[1]:find("[GIMMICK_ATTRIBUTE] market.rbxm::Market.Door", 1, true)
				and messages[1]:find("PromptText"),
			"Missing prompt must identify the exact door"
		)
		part:SetAttribute("PromptText", "Open")
		part:SetAttribute("CooldownSeconds", -1)
		model.inspect(decoded, "market.rbxm", report)
		assert(#messages == 2 and messages[2]:find("CooldownSeconds"), "Negative cooldown accepted")
	end)

	test("typed event steps resolve shared and local assets", function()
		local messages, report = capture()
		local function check(event: events.Event)
			events.validate(
				"intro.cutscene.json",
				event,
				{ ["assets/ui/icon.svg"] = true },
				{ ["games/a/assets/hit.wav"] = true },
				report
			)
		end
		check({
			steps = {
				{ duration = 0, asset = "assets/ui/icon.svg" },
				{ duration = 1, asset = "games/a/assets/hit.wav" },
			},
		})
		assert(#messages == 0, "Valid steps rejected")
		check({ steps = { { duration = -1, asset = "games/b/assets/hit.wav" } } })
		assert(
			#messages == 2 and messages[1]:find("EVENT_DURATION") and messages[2]:find("EVENT_ASSET"),
			"Expected both violations"
		)
		check({ steps = {} })
		assert(#messages == 3 and messages[3]:find("EVENT_STEPS"), "Empty event accepted")
	end)
end
