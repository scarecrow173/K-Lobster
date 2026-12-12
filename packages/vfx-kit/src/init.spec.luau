--!strict

local VfxKit = require("../src")
local presets = require("../src/presets.vfx")

type Test = (name: string, body: () -> ()) -> ()

local function close(actual: number, expected: number, epsilon: number?)
	assert(math.abs(actual - expected) <= (epsilon or 1e-6), `expected {expected}, got {actual}`)
end

return function(test: Test)
	test("accepts the bundled layered effect presets", function()
		for name, preset in presets do
			local issues = VfxKit.validatePreset(preset)
			assert(#issues == 0, `{name}: {table.concat(issues, ", ")}`)
		end
	end)

	test("interpolates scalar curves linearly", function()
		local curve = {
			{ time = 0, value = 0 },
			{ time = 0.5, value = 2 },
			{ time = 1, value = 1 },
		}
		close(VfxKit.sampleCurve(curve, 0.25), 1)
		close(VfxKit.sampleCurve(curve, 0.75), 1.5)
		close(VfxKit.sampleCurve(curve, -1), 0)
		close(VfxKit.sampleCurve(curve, 2), 1)
	end)

	test("interpolates colors per channel", function()
		local sequence = {
			{ time = 0, color = { red = 0, green = 0.2, blue = 1 } },
			{ time = 1, color = { red = 1, green = 0.6, blue = 0 } },
		}
		local color = VfxKit.sampleColor(sequence, 0.5)
		close(color.red, 0.5)
		close(color.green, 0.4)
		close(color.blue, 0.5)
	end)

	test("rejects malformed preset data", function()
		local issues = VfxKit.validatePreset({
			textureAssetKey = "",
			lifetime = { min = 2, max = 1 },
			speed = { min = -1, max = 0 },
			sizeSequence = { { time = 0.2, value = 1 } },
			transparencySequence = {},
			colorSequence = {},
			rate = -1,
		})
		assert(#issues >= 6, `expected several issues, got {#issues}`)
	end)
end
