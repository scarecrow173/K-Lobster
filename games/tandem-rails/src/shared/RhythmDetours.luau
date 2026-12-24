--!strict
-- Gameplay symbols only. The two variants share cooperation opportunities,
-- but G-1 passes single taps and G-2 trades steering holds for partner strikes.
type Row = { string }
local rows: { [string]: Row } = {
	-- G-2 front / rear, G-1 front / rear, team rule.
	give = { "L...R...", "..x...x.", "x...x...", "..x...x.", "relay" },
	take = { "..R...L.", "x...x...", "..x...x.", "x...x...", "relay" },
	duck = { "R...L...", ".x.x..x.", "x...x...", ".x.x..x.", "interlock" },
	sprint = { "L..R..L.", ".xx.xx.x", "x..x..x.", ".xx.xx.x", "interlock" },
	swerve = { "r.<...u.", ".xx.x.x.", "x.x...x.", ".x.x.x.x", "interlock" },
	swing = { "l...>.u.", ".x.x..x.", "x...x.x.", ".x.x.x.x", "interlock" },
	glide = { "l.....u.", "..xx..x.", "x...x...", "..xx..x.", "relay" },
	thread = { "r..uR...", ".xx...x.", "x..xx...", ".xx...x.", "interlock" },
	answer = { "L.....R.", "..x...x.", "x.....x.", "..x...x.", "sync" },
	dodge = { "R..L..R.", ".xx...x.", "x..x..x.", ".xx...x.", "sync" },
	burst = { "x.....x.", "x.....x.", "x.....x.", "x.....x.", "burst" },
}
local routes: { [string]: { string } } = {
	boss = {
		-- Four bars to spot the paw. Keep the first landing sparse.
		"give",
		"take",
		"duck",
		"answer",
		"give",
		"duck",
		"take",
		"dodge",
		"swerve",
		"take",
		"swing",
		"answer",
		"duck",
		"sprint",
		"duck",
		"dodge",
		-- A second rush, then a short opening to escape.
		"take",
		"sprint",
		"give",
		"answer",
		"swerve",
		"swing",
		"sprint",
		"burst",
		"give",
		"take",
		"glide",
		"answer",
		"duck",
		"take",
		"give",
		"answer",
	},
	cupboard = {
		-- Trade sides through the doors, then weave around the cups.
		"take",
		"give",
		"glide",
		"answer",
		"give",
		"glide",
		"take",
		"dodge",
		"glide",
		"thread",
		"swing",
		"answer",
		"thread",
		"swerve",
		"glide",
		"answer",
		-- The key changes here. The speed and hold duration do not.
		"glide",
		"thread",
		"swerve",
		"answer",
		"swing",
		"swerve",
		"thread",
		"burst",
		"take",
		"give",
		"glide",
		"answer",
		"give",
		"take",
		"duck",
		"answer",
	},
}

return function(mode: string, scene: string, bar: number): (string, string, string)
	local row = rows[assert(routes[scene][bar], "incomplete scene chart: " .. scene)]
	if mode == "G-1" then
		return row[3], row[4], row[5]
	end
	local kind = if row[1]:find("u", 1, true) then "overlap" else row[5]
	return row[1], row[2], kind
end
