--!strict
local Layout = require(script.Parent.Layout)
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local neon = Enum.Material.Neon
local Signs = {}
local judgment = -17
local halfBand = 1.8
local orange, cyan = "ff661a", "05cdea"

Signs.judgment = judgment

function Signs.receptors(parent: Instance, origin: CFrame, layout: Layout.CrossSection)
	local thresholdWidth = 2 * layout.edge + 1
	local p = parts(parent, origin * cf(0, 0.5, judgment))
	p.part("ThresholdShadow", cf(0, -0.08, 0), v(thresholdWidth, 0.13, 0.62), "4f342c")
	local line = p.part("Judgment", cf(), v(thresholdWidth, 0.09, 0.23), "fff9db", neon)
	local receivers = {}
	for lane = -1, 1 do
		if layout.split and lane == 0 then
			continue
		end
		local x = layout.laneX * lane
		local edges: { Part } = {}
		receivers[lane] = edges
		if layout.split and lane == -1 then
			local last = v(x + 1.84, 0.05, 0)
			for i = 1, 16 do
				local theta = math.pi * i / 8
				local at = v(x + 1.84 * math.cos(theta), 0.05, 1.84 * math.sin(theta))
				table.insert(edges, p.line("Receiver", last, at, 0.15, "fff7e6", neon))
				last = at
			end
			continue
		end
		for _, s in { -1, 1 } do
			local left, right = v(x + s * halfBand, 0.05, 0), v(x - s * halfBand, 0.05, 0)
			local tip = v(x, 0.05, s * (if layout.split then halfBand else 1.15))
			table.insert(edges, p.line("Receiver", left, tip, 0.15, "fff7e6", neon))
			table.insert(edges, p.line("Receiver", right, tip, 0.15, "fff7e6", neon))
		end
	end
	return receivers, line
end

function Signs.band(parent: Instance, center: boolean, overlap: boolean)
	local p = parts(parent, cf())
	local length = 1
	local tint = if center then cyan else orange
	p.part("Hold", cf(), v(2 * halfBand, 0.12, length), tint, neon).Transparency = 0.27
	for _, edge in { -1, 1 } do
		p.part("Binding", cf(edge * halfBand, 0.07, 0), v(0.16, 0.1, length), tint, neon)
		p.part(
			"Thread",
			cf(edge * (halfBand - 0.13), 0.07, 0),
			v(0.10, 0.1, length),
			if overlap then "f7abff" else "fff2c2",
			neon
		)
		if overlap then
			p.part("Overlap", cf(edge * (halfBand + 0.19), 0.04, 0), v(0.18, 0.13, length), "bf4bff", neon)
		end
	end
end

function Signs.link(parent: Instance, burst: boolean, width: number)
	local p = parts(parent, cf())
	if burst then
		p.part("Burst", cf(), v(width, 0.14, 0.55), "ffc454", neon)
		local badge = parts(parent, angles(0.48, 0, 0))
		badge.oval("Sun", cf(), v(3.2, 0.32, 3.2), "e66c21", neon)
		for i = 0, 3 do
			badge.part(
				"Ray",
				cf(0, 0.23, 0) * angles(0, i * math.pi / 4, 0),
				v(0.35, 0.16, if i % 2 == 0 then 3.7 else 2.63),
				"fffbb5",
				neon
			)
		end
		return
	end
	p.part("Sync", cf(), v(width, 0.15, 1.65), "bc42fa", neon).Transparency = 0.25
	for _, edge in { -1, 1 } do
		p.part("Seam", cf(0, 0.04, edge * 0.83), v(width, 0.12, 0.13), "ed99ff", neon)
	end
	-- A chain sits only in the gap between the two targets of this sync.
	local badge = parts(parent, cf(0, 0.28, 0) * angles(0.34, 0.5, 0))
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

function Signs.marker(parent: Instance, glyph: string, lane: number, relay: boolean)
	local p = parts(parent, cf())
	if relay then
		-- One gold stud facing the partner identifies the pass without an extra button.
		p.oval("RelayStud", cf(-lane * 3.35, 0.2, 0), v(0.92, 0.66, 0.92), "ffcf35", neon)
	end
	if glyph == "Circle" then
		local up = angles(0, 0, math.pi / 2)
		p.disc("Circle", up, 0.32, 5, Layout.paint[1].glow, neon)
		p.disc("Edge", cf(0, 0.18, 0) * up, 0.15, 4.53, "fff0df", neon)
		p.disc("Inlay", cf(0, 0.28, 0) * up, 0.12, 3.82, "dd102b", neon)
	elseif glyph == "Release" then
		local width = halfBand - 0.15
		for _, side in { -1, 1 } do
			local x = side * (width / 2 + 0.3)
			p.part("Release", cf(x, 0, 0), v(width, 0.26, 0.73), if lane == 0 then cyan else orange, neon)
			p.part("Break", cf(x, 0.15, 0), v(width, 0.07, 0.34), "fffae5", neon)
		end
	elseif glyph == "Diamond" then
		local rotate = angles(0, math.pi / 4, 0)
		p.part("Diamond", rotate, v(4, 0.32, 4), if lane == 0 then cyan else Layout.paint[2].glow, neon)
		p.part("Edge", cf(0, 0.18, 0) * rotate, v(3.65, 0.15, 3.65), "ddffff", neon)
		p.part("Inlay", cf(0, 0.28, 0) * rotate, v(3.26, 0.12, 3.26), if lane == 0 then "0088ae" else "1054dc", neon)
	else
		local switch = glyph == "Switch"
		p.oval("Direction", cf(), v(5.35, 0.61, 4.5), orange, neon)
		p.oval("Cap", cf(0, 0.18, 0), v(4.85, 0.43, 4.05), "f65812")
		if glyph == "Button" then
			p.oval("Button", cf(0, 0.37, 0), v(2.35, 0.29, 2.35), "fff3be", neon)
			p.oval("Dot", cf(0, 0.46, 0), v(1.43, 0.23, 1.43), "e86722")
			return
		end
		if glyph == "Repeat" then
			p.oval("Ring", cf(0, -0.06, 0), v(6.4, 0.28, 5.85), "fffcce", neon)
			p.oval("Rim", cf(0, 0.04, 0), v(5.9, 0.24, 5.3), "a13b1c")
		end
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

return Signs
