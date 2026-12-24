--!strict
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local fur = Enum.Material.SmoothPlastic
local ink, white, honey = "373040", "fff1d8", "ffca5a"

-- All facial features face +Z, towards the camera. Keep the reaching paw beyond the chart.
local function paw(parent: Instance, origin: CFrame)
	local p = parts(parent, origin)
	p.oval("Sock", cf(), v(27, 27, 19), white, fur)
	p.oval("Pad", cf(0, -3, 9), v(13, 10, 3.2), "bc6861")
	for i = -1, 1 do
		local toe = cf(i * 9, 10 - math.abs(i) * 4, 3.8) * angles(0, 0, -i * 0.6)
		p.oval("Toe", toe, v(10, 12, 14), white, fur)
		p.oval("Bean", toe * cf(0, 0.4, 6.8), v(4.9, 6, 2.5), "da877d")
	end
end

return function(parent: Instance, origin: CFrame)
	local model = Instance.new("Model")
	model.Name = "Kitten"
	model.WorldPivot = origin * cf(53, 9, -178)
	model.Parent = parent
	local p = parts(model, origin * cf(53, 9, -178) * angles(0, -0.25, -0.19))
	p.oval("Crown", cf(), v(99, 90, 75), ink, fur)
	p.oval("Bib", cf(0, -26, 19), v(76, 44, 44), white, fur)
	p.oval("Blaze", cf(0, 2, 33), v(23, 61, 13), white, fur)
	p.oval("Mouth", cf(0, -15, 41.7), v(19, 19, 3), "53212d")
	p.oval("Tongue", cf(0, -19.4, 42.85), v(13, 9, 2.1), "ee7680")
	for _, side in { -1, 1 } do
		local ear = cf(side * 34, 29, -1) * angles(0, 0, -side * 0.45)
		p.oval("Ear", ear, v(26, 48, 21), ink, fur)
		p.oval("Rose", ear * cf(0, 0, 5), v(18, 39, 15), "c47779", fur)
		local eye = cf(side * 20.6, 6, 31.3) * angles(0, side * 0.32, 0)
		p.oval("Lid", eye, v(25, 29, 10), "292130")
		p.oval("Iris", eye * cf(0, -0.6, 1.88), v(22.6, 26, 11.3), honey)
		p.oval("Pupil", eye * cf(-side * 2.15, -2.29, 5.15), v(12.2, 20, 7.5), "201e28")
		p.oval("Catchlight", eye * cf(-side * 2.15 - 2.1, 2.1, 9.1), v(4.1, 4.4, 2.1), "fffcd9")
		p.oval("Spark", eye * cf(-side * 2.15 + 2, -5.9, 8.63), v(1.94, 2.03, 1.04), "fff6ca")
		p.oval("Muzzle", cf(side * 10.5, -6.1, 38.4), v(24.3, 14.35, 16.6), white, fur)
		p.oval("Fang", cf(side * 6.2, -12.1, 43.5), v(2.6, 5.5, 2.31), "ffffef")
		p.oval("Cheek", cf(side * 29.4, -9, 31.5) * angles(0, side * 0.46, 0), v(10, 4, 2), "ed9280", fur)
		for i = -1, 1 do
			p.line("Whisker", v(side * 16, -6 + i * 2, 44), v(side * (51 - 2 * i * i), -7 + i * 10, 42), 0.42, "ffeacd")
		end
	end
	p.oval("Nose", cf(0, -1.5, 46.3), v(9, 5.1, 3.9), "df797a")
	p.oval("NoseTip", cf(0, -3, 46.4), v(5, 4.3, 3.3), "df797a")
	p.oval("Glint", cf(-1.41, -0.91, 47.96), v(2.31, 0.8, 1), "ffe1c8")
	paw(model, origin * cf(-2, 15, -137) * angles(-0.16, -0.1, 0.31))
	return model
end
