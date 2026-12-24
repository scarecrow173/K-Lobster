--!strict
-- The same choices feed the Studio buttons, local shortcuts and AgentBridge.
type Choice = {
	name: string,
	action: string,
	mode: string,
	view: string,
	key: string,
	label: string,
	pad: string?,
}

local choices: { Choice } = {
	{ name = "RhythmOne", action = "StartG1", mode = "G-1", view = "2d", key = "Six", label = "6" },
	{ name = "RhythmTwo", action = "StartG2", mode = "G-2", view = "2d", key = "Seven", label = "7" },
	{ name = "RhythmPreview", action = "PreviewG2", mode = "G-2", view = "preview", key = "Eight", label = "8" },
	{
		name = "RhythmTwinRide",
		action = "StartG1Ride",
		mode = "G-1",
		view = "3d",
		key = "G",
		label = "G",
		pad = "ButtonX",
	},
	{
		name = "RhythmRide",
		action = "StartG2Ride",
		mode = "G-2",
		view = "3d",
		key = "Nine",
		label = "9",
		pad = "ButtonY",
	},
}
local actions: { [string]: Choice } = {}
local keys: { [string]: string } = {}
for _, item in choices do
	actions[item.action] = item
	keys[item.key] = item.action
	if item.pad then
		keys[item.pad] = item.action
	end
end

local function title(item: Choice, playStation: boolean)
	local shortcut = item.label
	if item.pad then
		local icon = if item.pad == "ButtonX"
			then (if playStation then "□" else "X")
			else (if playStation then "△" else "Y")
		shortcut ..= " / " .. icon
	end
	return shortcut .. "    " .. item.mode .. "  " .. (if item.view == "preview" then "構図" else item.view:upper())
end

return { choices = choices, actions = actions, keys = keys, title = title }
