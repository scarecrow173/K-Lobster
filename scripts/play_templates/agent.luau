--!strict

local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local events = {}
local score = 0
for i, symbol in { "circle", "square" } do
	local elapsed = i - 1
	local actions = { "Circle", "Square", "Wait" }
	print(serde.encode("json", {
		role = "Player",
		event = "match",
		view = { elapsed = elapsed, symbol = symbol, score = score },
		actions = actions,
		question = "Which shape matches the symbol?",
		budget = 0.8,
		epoch = 1,
		replan = false,
	}))
	local action = string.gsub(assert(stdio.readLine(), "expected player input"), "%s+$", "")
	assert(table.find(actions, action), "invalid action")
	table.insert(events, { role = "Player", at = elapsed, kind = "decisionInput", value = action })
	if action ~= "Wait" then
		table.insert(events, { role = "Player", at = elapsed, kind = "input", value = action })
		if string.lower(action) == symbol then
			score += 1
		end
	end
end
print(
	serde.encode(
		"json",
		{ result = { mode = process.args[1], elapsed = 2, score = score, clear = score == 2, events = events } }
	)
)
