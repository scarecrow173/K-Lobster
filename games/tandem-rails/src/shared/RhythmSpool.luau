--!strict
-- Two-player game prompts for 糸巻きリレー. One column per eighth of a bar.
-- A and B are seats, + is the scored pair. Everything is a single button tap.
local rows: { { string } } = {
	-- Dispatch. Learn both sounds, then meet at the last strong attack before the rest.
	{ "A.B.A.B." },
	{ "B.A.B..." },
	{ "A.B.A.B." },
	{ "B.A.+...", "sync" },
	{ "A.B.A.B.", "relay" },
	{ "B.A.B.A.", "relay" },
	{ "AB.AB.A.", "interlock" },
	{ "B.A.B.+.", "sync" },
	-- Climb. Fill the other player's gaps as the winding slows. Leave air just before the crest.
	{ "ABABA.B.", "interlock" },
	{ "BABAB.A.", "interlock" },
	{ "A.BA..B.", "relay" },
	{ "B.A.B.+.", "sync" },
	{ "BABAB.AB", "interlock" },
	{ "ABABA.BA", "interlock" },
	{ "B.A.B.A.", "relay" },
	{ "A.B...+.", "burst" },
	-- Drop. Leave a beat between passes on entry. Let just one hand answer on an offbeat.
	{ "A.B.A.B.", "relay" },
	{ "B.A.B.A.", "relay" },
	{ "A.BA.BA.", "interlock" },
	{ "B.A.B.+.", "sync" },
	{ "B.AB.AB.", "interlock" },
	{ "ABA.B.A.", "interlock" },
	{ "B..AB.A.", "relay" },
	{ "A.B.A.+.", "sync" },
	-- Junction and lock. Recall the opening with the lead reversed. Clear the splice.
	{ "B.A.B.A.", "relay" },
	{ "A.B.A...", "relay" },
	{ "BAB.A.B.", "interlock" },
	{ "A.B.+...", "sync" },
	{ "ABA.BA.B", "interlock" },
	{ "A.B.A...", "relay" },
	{ "B.A..BA.", "relay" },
	{ "A.B...+.", "burst" },
	-- Return. Re-establish the two sides, then play back the climb in the other order.
	{ "B.A.B.A.", "relay" },
	{ "A.B.A.B.", "relay" },
	{ "BABA.B.A", "interlock" },
	{ "B.A.B.+.", "sync" },
	{ "ABABA.B.", "interlock" },
	{ "B..AB.A.", "relay" },
	{ "ABABABAB", "interlock" },
	{ "A.B.A.+.", "sync" },
	-- Sprint. Trade the quick answer. The fourth bar cashes in the shared gauge.
	{ "BAB.A.B.", "interlock" },
	{ "A.B.A.B.", "relay" },
	{ "B.A.B.+.", "sync" },
	{ "A.B...+.", "burst" },
	{ "BABAB.A.", "interlock" },
	{ "A.B.A.B.", "relay" },
	{ "B.AB..A.", "relay" },
	{ "A.B.A.+.", "sync" },
	-- Finish. Bring back both leaders. On the last bar the two audible accents are on 1 and 3.
	{ "B.A.B.A.", "relay" },
	{ "A.B.A.B.", "relay" },
	{ "BABAB.A.", "interlock" },
	{ "A.B.A.+.", "sync" },
	{ "BABABAB.", "interlock" },
	{ "B.A..BA.", "relay" },
	{ "ABAB..+.", "sync" },
	{ "A...+...", "burst" },
}

local function row(bar: number)
	local line, kind = rows[bar][1], rows[bar][2]
	assert(not line:find("[^AB+.]"), "unknown seat in Spool bar " .. bar)
	local pair = line:find("+", 1, true)
	assert((pair ~= nil) == (kind == "sync" or kind == "burst"), "misplaced pair in Spool bar " .. bar)
	assert(not pair or not line:find("+", pair + 1, true), "multiple pairs in Spool bar " .. bar)
	local left = line:gsub("[A+]", "x"):gsub("B", ".")
	local right = line:gsub("[B+]", "x"):gsub("A", ".")
	return left, right, kind, pair
end

return { id = "spool-v1", row = row }
