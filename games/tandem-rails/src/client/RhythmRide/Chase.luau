--!strict
-- Frame the white line first. A small look-ahead is enough to move the
-- vanishing point without making the player chase a moving receptor.
local Layout = require(script.Parent.Layout)
local Path = require(script.Parent.Parent.RhythmPath)
local signs = require(script.Parent.RailSigns)
local v = Vector3.new
local focus = v(0, 0.5, signs.judgment)

return function(origin: CFrame, ride: Path.Ride, aspect: number, reduced: boolean, layout: Layout.CrossSection)
	local m = ride.motion
	local lift = if reduced then 0 else m.climb
	local dive = if reduced then 0 else m.dive
	local crest = if reduced then 0 else m.crest
	local turn = if reduced then 0 else m.turn
	local lag = if reduced then 0 else ride.lag
	local burst = if reduced then 0 else m.burst
	local tension = if reduced then 0 else m.tension
	local eye =
		v(-3.1 * turn, 18.5 - lift + 6.2 * crest + 4.0 * dive, 23.5 + 1.3 * lift - 5.8 * crest - 9.1 * dive + lag)
	local field = 49 - 5 * lift - tension + 6 * crest + 18 * dive + 4 * burst
	local half = math.tan(math.rad(field / 2))
	-- Blend the current sightline with a future point on the same curve
	-- used to place notes. Allow more lead in yaw than in pitch.
	local target = focus
	if not reduced then
		local ahead = ride.ahead
		local dx = math.clamp(ahead.X * 0.56, -2.15, 2.15)
		local forward = math.clamp(-ahead.Z * 0.05, 0, 3.6)
		target += v(dx, 0.05 * ahead.Y, -forward)
	end
	local sight = CFrame.lookAt(eye, target)
	local rise = math.atan((0.087 + 0.025 * lift - 0.036 * dive + (if reduced then 0.053 else 0)) * half)
	local camera = origin * sight * CFrame.Angles(rise, 0, 0) * CFrame.Angles(0, 0, -math.rad(3.6) * turn)
	return camera, math.deg(2 * math.atan(half * math.max(1, layout.minAspect / aspect))), origin * CFrame.new(target)
end
