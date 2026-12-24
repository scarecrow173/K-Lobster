--!strict
-- A rail-mounted camera. All offsets are sampled from musical position;
-- a frame drop cannot leave a spring chasing last bar's camera target.
local Path = require(script.Parent.Parent.RhythmPath)
local signs = require(script.Parent.RailSigns)
local v = Vector3.new

return function(origin: CFrame, ride: Path.Ride, aspect: number, reduced: boolean)
	local lift = if reduced then 0 else ride.climb
	local dive = if reduced then 0 else ride.dive
	local crest = if reduced then 0 else ride.crest
	local turn = if reduced then 0 else ride.turn
	-- Ease back on the chain lift, peek over the lip, then push in as the
	-- car tips down. Aim around the judgment line so the HUD remains legible.
	local eye =
		v(-3.1 * turn, 18.5 - 1.0 * lift + 6.2 * crest + 4.0 * dive, 23.5 + 1.3 * lift - 5.8 * crest - 9.1 * dive)
	local field = 49 - 6 * lift + 6 * crest + 17 * dive
	local half = math.tan(math.rad(field / 2))
	local focus = v(0, 0.5, signs.judgment)
	local sight = CFrame.lookAt(eye, focus)
	local rise = math.atan((0.14 + 0.025 * lift - 0.036 * dive) * half)
	local camera = origin * sight * CFrame.Angles(rise, 0, 0) * CFrame.Angles(0, 0, math.rad(6) * turn)
	return camera, math.deg(2 * math.atan(half * math.max(1, 1.1 / aspect)))
end
