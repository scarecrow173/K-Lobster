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
	local eye, target = v(0, 18.5, 23.5), focus
	local field, framing, roll = 49, 0.14, 0
	if not reduced then
		-- Rise above the lip, let the car leave first, then pursue it close
		-- to the rails. A successful pair must not punch through the pause.
		local lift, dive, peek = m.climb * (1 - m.hang), m.chase, m.peek
		local release = dive * (1 - 0.14 * m.load)
		local pressure = m.load * (1 - dive)
		local turn = m.turn * (1 - 0.88 * peek)
		local lag = ride.lag * (1 - peek)
		local burst = m.burst * (1 - m.crest)
		eye += v(
			-3.55 * turn,
			-1.2 * lift + 8.6 * peek - 3.1 * release - 1.3 * pressure - 0.32 * m.compression,
			1.3 * lift - 4.4 * peek - 11 * release - 3 * pressure + 0.36 * lag
		)
		field = math.min(79, 49 - 5 * lift - 1.5 * m.tension + 10 * peek + 26 * dive + 6 * pressure + 4 * burst)
		framing = 0.084 + lift * 0.035 - 0.11 * peek - 0.078 * release + 0.033 * pressure
		roll = -math.rad(5.4) * turn
		target += v(math.clamp(ride.ahead.X * 0.63, -2.6, 2.6), 0.045 * ride.ahead.Y, -3.2 - 0.4 * dive)
	end
	local half = math.tan(math.rad(field / 2))
	local camera = origin * CFrame.lookAt(eye, target) * CFrame.Angles(math.atan(framing * half), 0, roll)
	return camera, math.deg(2 * math.atan(half * math.max(1, layout.minAspect / aspect))), origin * CFrame.new(target)
end
