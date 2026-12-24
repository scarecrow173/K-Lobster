--!strict
-- Gameplay prompts, not the notes of the accompaniment. One column per eighth.
-- The chart describes a shared cart; musical time comes from RhythmTransport.
type Row = { string }
local rows: { Row } = {
	-- Dispatch: learn the direction chord, then leave an opening for the partner.
	{ "L...R...", "..x...x." },
	{ "R...L...", "..x...x." },
	{ "L.....R.", "..xx...." },
	{ "R...L...", "..x..x.." },
	{ "L...R...", "..x...x.", "relay" },
	{ "..L...R.", "x...x...", "relay" },
	{ "L..R....", "..x..x..", "interlock" },
	{ "R.....L.", "..x...x.", "sync" },
	-- Climb: sustain each other's gestures, then practise switching and re-pressing.
	{ "r.....u.", ".xx.x.x.", "overlap" },
	{ "l.>.<.u.", "d.....u.", "overlap" },
	{ "l...uL..", ".x.x..x.", "overlap" },
	{ "R...L...", "d.....u.", "overlap" },
	{ "r.<...u.", ".x..x..x", "overlap" },
	{ "l...>.u.", "x.xx.x..", "overlap" },
	{ "r..ur.u.", "..x..x..", "overlap" },
	{ "L.....R.", "..x...x.", "sync" },
	-- Drop: thinner onset density on the crest; alternate hands at speed.
	{ "R...L...", "..x...x.", "relay" },
	{ "..R...L.", "x...x...", "relay" },
	{ "L...R...", "..x..x.x", "interlock" },
	{ "R.....L.", "..xx..x.", "sync" },
	{ "l...>.u.", ".xx.x.x.", "overlap" },
	{ "R...L...", "d.....u.", "overlap" },
	{ "R..L..R.", ".xx.xx.x", "interlock" },
	{ "L.....R.", "..x...x.", "sync" },
	-- Junction: leave both hands free on the last eighth before the splice.
	{ "L...R...", "..x...x.", "relay" },
	{ "..L...R.", "x...x...", "relay" },
	{ "l..uL...", "..x..xx.", "overlap" },
	{ "R.....L.", "..x...x.", "sync" },
	{ "R..L..R.", ".xx.xx.x", "interlock" },
	{ "l.>...u.", "d.....u.", "overlap" },
	{ "R...L...", "..x...x.", "relay" },
	{ "x.....x.", "x.....x.", "burst" },
	-- Resume: same opening as the teaching frame at bar 33.
	{ "l.>ur.<u", "xx.xx.xx", "sync" },
	{ "r.<ul.>u", "xx.xx.xx", "sync" },
	{ "R...L...", "..x...x.", "relay" },
	{ "..L...R.", "x...x...", "relay" },
	{ "l..uL...", "..xx..x.", "overlap" },
	{ "r.<.>.u.", "d.....u.", "overlap" },
	{ "L..R..L.", ".xx.xx.x", "interlock" },
	{ "L.....R.", "..xx..x.", "sync" },
	-- Sprint: new colour, same speed. Build back up to the burst.
	{ "R...L...", "..x...x.", "relay" },
	{ "..R...L.", "x...x...", "relay" },
	{ "l...uL..", ".xx...x.", "overlap" },
	{ "R.....L.", "..xx..x.", "sync" },
	{ "r.<ul.>u", "xx.xx.xx", "sync" },
	{ "l.>ur.<u", "xx.xx.xx", "sync" },
	{ "R..L..R.", ".xx.xx.x", "interlock" },
	{ "x.....x.", "x.....x.", "burst" },
	-- Finish: alternating hands, two joined accents and room to release.
	{ "l.>...u.", "d.....u.", "overlap" },
	{ "r.<...u.", "xx.x.xx.", "overlap" },
	{ "L..R..L.", ".xx.xx.x", "interlock" },
	{ "x.....x.", "x.....x.", "burst" },
	{ "L...R...", "..x...x.", "relay" },
	{ "..L...R.", "x...x...", "relay" },
	{ "l.>ur.<u", "xx.xx.xx", "sync" },
	{ "x.....x.", "x.....x.", "burst" },
}
return rows
