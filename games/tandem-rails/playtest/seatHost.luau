--!nonstrict
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local policy = require("./policy")
local Decisions = require("../src/shared/SeatDecisions")

local config = serde.decode("json", stdio.readLine())
local fixed = if config.controller == "fixed-policy"
	then policy(config.role, config.profile, config.offset, function() end)
	else nil
print("ready")
while true do
	local line = stdio.readLine()
	if not line or line == "" then
		break
	end
	local message = serde.decode("json", line)
	local inputs = {}
	local function emit(action, delay)
		assert(Decisions.validInput(config, config.role, action), "invalid seat action")
		table.insert(inputs, { delay or 0, action })
	end
	if fixed then
		fixed(message.view, emit)
	else
		local plan = assert(message.plans[message.choice], "action not offered to this seat")
		for _, item in plan do
			emit(item[2], item[1])
		end
	end
	print(serde.encode("json", { inputs = inputs }))
end
