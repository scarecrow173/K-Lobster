--!strict

local reporter = require("./reporter")
local vfx = require("./vfx_regulation")

type Test = (name: string, body: () -> ()) -> ()

local function capture()
	local messages = {}
	local report = reporter.new(function(message)
		table.insert(messages, message)
	end)
	return messages, report
end

local function preset()
	return {
		textureAssetKey = "assets/vfx/pipeline_probe_spark.svg",
		rate = 12,
		burstCount = 20,
		lifetime = { min = 0.2, max = 1 },
		speed = { min = 1, max = 2 },
		sizeSequence = {
			{ time = 0, value = 0 },
			{ time = 1, value = 1 },
		},
		transparencySequence = {
			{ time = 0, value = 0 },
			{ time = 1, value = 1 },
		},
		colorSequence = {
			{ time = 0, color = { red = 1, green = 1, blue = 1 } },
			{ time = 1, color = { red = 1, green = 0, blue = 0 } },
		},
	}
end

return function(test: Test)
	test("accepts a preset within the mobile particle budget", function()
		local messages, report = capture()
		vfx.validate("test.vfx.luau", "spark", preset(), { ["assets/vfx/pipeline_probe_spark.svg"] = true }, {}, report)
		assert(#messages == 0, table.concat(messages, "\n"))
	end)

	test("reports rate, burst, lifetime and missing texture violations", function()
		local data = preset()
		data.rate = 101
		data.burstCount = 81
		data.lifetime.max = 10.1
		data.textureAssetKey = "assets/vfx/missing.svg"
		local messages, report = capture()
		vfx.validate("test.vfx.luau", "spark", data, { ["assets/vfx/pipeline_probe_spark.svg"] = true }, {}, report)
		assert(#messages == 4, `expected 4 violations, got {#messages}`)
		assert(messages[1]:find("[VFX_RATE]", 1, true), messages[1])
		assert(messages[2]:find("[VFX_BURST]", 1, true), messages[2])
		assert(messages[3]:find("[VFX_LIFETIME]", 1, true), messages[3])
		assert(messages[4]:find("[VFX_TEXTURE]", 1, true), messages[4])
	end)
end
