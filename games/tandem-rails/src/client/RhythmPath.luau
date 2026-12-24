--!strict
-- Express a shared arc in a moving coordinate system at the judgment line.
-- Lateral offsets give the two G-1 rails equal length on this vertical profile.
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local Course = require(shared.RhythmCourse)
local cf, angles = CFrame.new, CFrame.Angles

return function(clock: Transport.Clock)
	local course = Course(clock)
	local beat, base = 0, cf()
	local z0, y0 = 0, 0
	local function update(seconds: number, line: CFrame)
		beat = clock.at(seconds)
		local z, y, pitch = course.point(beat)
		-- The chase rig absorbs most of the grade. This keeps a crest from
		-- obscuring a hit, while leaving a visible incline against the scenery.
		z0, y0 = z, y
		base = line * angles(-pitch * 0.68, 0, 0)
		return beat, pitch
	end
	local function at(offset: number): CFrame
		local z, y, pitch = course.point(beat + offset)
		return base * cf(0, y - y0, z0 - z) * angles(pitch, 0, 0)
	end
	return { course = course, update = update, at = at }
end
