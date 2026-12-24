--!strict
local shared = game:GetService("ReplicatedStorage").Shared
local Chart = require(shared.RhythmChart)
local project = require(shared.G2RailFrame)
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local metal, wood, neon = Enum.Material.Metal, Enum.Material.Wood, Enum.Material.Neon
local judgment, speed = -17, 55
-- Only the side lanes widen. The middle rails still sit under the cart's wheels.
local edgeRail = 13
local thresholdWidth = 2 * edgeRail + 1
local outer = edgeRail - 3.25
local halfBand = 1.8
local orange, cyan = "ff661a", "05cdea"

local function track(parent: Instance, origin: CFrame)
	local p = parts(parent, origin)
	local timbers = { "925335", "a56643", "865138", "aa6940", "965d44" }
	for i = 0, 45 do
		local z = 12 - i * 3.8
		p.part("Sleeper", cf(0, -1, z), v(2 * edgeRail + 2, 0.86, 2.76), timbers[1 + i % #timbers], wood)
		if i < 18 then
			for _, x in { -edgeRail + 1, -4.65, 4.65, edgeRail - 1 } do
				p.disc("Pin", cf(x, -0.52, z) * angles(0, 0, math.pi / 2), 0.14, 0.32, "614441", metal)
			end
		end
	end
	for _, x in { -edgeRail, -3.8, 3.8, edgeRail } do
		p.part("Stringer", cf(x, -2.5, -73), v(1.75, 2.3, 173), "633828", wood)
		p.part("Foot", cf(x, -0.48, -73), v(0.89, 0.19, 173), "493637", metal)
		p.part("Web", cf(x, -0.21, -73), v(0.34, 0.44, 173), "796564", metal)
		p.part("Rail", cf(x, 0.05, -73), v(0.6, 0.23, 173), "c5b3a8", metal)
		p.part("Polish", cf(x - 0.19, 0.17, -73), v(0.09, 0.03, 173), "fce5c9")
	end
	for z = -5, -158, -12 do
		p.part("Crossbeam", cf(0, -4.15, z), v(2 * edgeRail + 3, 1.5, 2), "714333", wood)
		for _, side in { -1, 1 } do
			p.part("Trestle", cf(side * 9, -18, z), v(2, 27, 2), "814c34", wood)
			p.line("Brace", v(side * 9, -5, z), v(-side * 9, -24, z), 1.2, "704130", wood)
		end
	end
end

local function receptors(parent: Instance, origin: CFrame)
	local p = parts(parent, origin * cf(0, 0.5, judgment))
	p.part("ThresholdShadow", cf(0, -0.08, 0), v(thresholdWidth, 0.13, 0.62), "4f342c")
	p.part("Judgment", cf(), v(thresholdWidth, 0.09, 0.23), "fff9db", neon)
	for _, x in { -outer, 0, outer } do
		for _, s in { -1, 1 } do
			local left, right = v(x + s * halfBand, 0.05, 0), v(x - s * halfBand, 0.05, 0)
			local tip = v(x, 0.05, s * 1.15)
			p.line("Receiver", left, tip, 0.15, "fff7e6", neon)
			p.line("Receiver", right, tip, 0.15, "fff7e6", neon)
		end
	end
end

local function band(parent: Instance, at: CFrame, length: number, center: boolean)
	local p = parts(parent, at)
	local tint = if center then cyan else orange
	p.part("Hold", cf(), v(2 * halfBand, 0.12, length), tint, neon).Transparency = 0.27
	for _, edge in { -1, 1 } do
		p.part("Binding", cf(edge * halfBand, 0.07, 0), v(0.16, 0.1, length), tint, neon)
		p.part("Thread", cf(edge * (halfBand - 0.13), 0.07, 0), v(0.10, 0.1, length), "fff2c2", neon)
	end
end

local function link(parent: Instance, at: CFrame)
	local p = parts(parent, at)
	p.part("Sync", cf(), v(outer, 0.15, 1.65), "bc42fa", neon).Transparency = 0.25
	for _, edge in { -1, 1 } do
		p.part("Seam", cf(0, 0.04, edge * 0.83), v(outer, 0.12, 0.13), "ed99ff", neon)
	end
	-- A chain sits only in the gap between the two targets of this sync.
	local badge = parts(parent, at * cf(0, 0.28, 0) * angles(0.34, 0.5, 0))
	badge.oval("Enamel", cf(), v(3.05, 0.22, 3.05), "8524d4", neon)
	for _, x in { -0.57, 0.57 } do
		local last = v(x + 0.69, 0.18, 0)
		for i = 1, 12 do
			local a = i * math.pi / 6
			local point = v(x + 0.69 * math.cos(a), 0.18, 0.45 * math.sin(a))
			badge.line("Chain", last, point, 0.18, "fffaf9", neon)
			last = point
		end
	end
end

local function sign(parent: Instance, at: CFrame, key: string, lane: number, seconds: number)
	-- Lower the far diamonds towards the track so consecutive eighths stay apart.
	local tilt = if lane == 0 then 0.12 * math.clamp(1 - seconds, 0, 1) else 0.13
	local p = parts(parent, at * angles(tilt, 0, 0))
	if key == "u" then
		local width = halfBand - 0.15
		for _, side in { -1, 1 } do
			local x = side * (width / 2 + 0.3)
			p.part("Release", cf(x, 0, 0), v(width, 0.26, 0.73), if lane == 0 then cyan else orange, neon)
			p.part("Break", cf(x, 0.15, 0), v(width, 0.07, 0.34), "fffae5", neon)
		end
	elseif lane == 0 then
		local rotate = angles(0, math.pi / 4, 0)
		p.part("Diamond", rotate, v(4, 0.32, 4), cyan, neon)
		p.part("Edge", cf(0, 0.18, 0) * rotate, v(3.65, 0.15, 3.65), "ddffff", neon)
		p.part("Inlay", cf(0, 0.28, 0) * rotate, v(3.26, 0.12, 3.26), "0088ae", neon)
	else
		local switch = key == "<" or key == ">"
		p.oval("Direction", cf(), v(5.35, 0.61, 4.5), orange, neon)
		p.oval("Cap", cf(0, 0.18, 0), v(4.85, 0.43, 4.05), "f65812")
		for _, offset in (if switch then { -0.86, 0.86 } else { 0 }) do
			for _, s in { -1, 1 } do
				p.line(
					"Chevron",
					v(offset - lane * 0.52, 0.45, s * 1.25),
					v(offset + lane * 0.58, 0.45, 0),
					0.35,
					"fffacd",
					neon
				)
			end
		end
	end
end

-- On the straight, the smallest slope from the eye to a rider is the top
-- of their silhouette, including accessories in their actual seat.
local function topSlope(eye: Vector3, rider: Model): number
	local slope = math.huge
	for _, part in rider:GetDescendants() do
		if not part:IsA("BasePart") or part.Transparency == 1 then
			continue
		end
		local half = part.Size / 2
		for _, x in { -half.X, half.X } do
			for _, y in { -half.Y, half.Y } do
				for _, z in { -half.Z, half.Z } do
					local offset = eye - part.CFrame * v(x, y, z)
					if offset.Z > 0 then
						slope = math.min(slope, offset.Y / offset.Z)
					end
				end
			end
		end
	end
	return slope
end

return function(scene: Instance, origin: CFrame, song: number)
	track(scene, origin)
	local parent = Instance.new("Model")
	parent.Name = "Cues"
	parent.WorldPivot = origin
	parent.Parent = scene
	receptors(parent, origin)
	local frame = project(Chart.make("G-2")).sample(song)
	for _, strip in frame.bands do
		local z = judgment - (strip.start + strip.stop) * speed / 2
		band(parent, origin * cf(strip.lane * outer, 0.4, z), (strip.stop - strip.start) * speed, strip.lane == 0)
	end
	for _, marker in frame.markers do
		local z = judgment - marker.seconds * speed
		local x = marker.lane * outer
		if marker.note.link == "sync" and marker.note.side == 1 then
			link(parent, origin * cf(x / 2, 0.66, z))
		end
		sign(parent, origin * cf(x, 0.93, z), marker.note.key, marker.lane, marker.seconds)
	end
	return function(eye: Vector3, rider: Model)
		local slope = topSlope(eye, rider)
		local box, size = parent:GetBoundingBox()
		local nearest = box.Position + v(0, -size.Y / 2, size.Z / 2)
		-- Move the entire chart together, without pushing it beyond the last sleeper.
		local depth = (eye.Y - nearest.Y) / math.max(0.01, slope - 0.009)
		local room = box.Position.Z - size.Z / 2 - (origin.Position.Z - 158)
		local shift = math.clamp(depth - (eye.Z - nearest.Z), 0, room)
		parent:PivotTo(origin - v(0, 0, shift))
	end
end
