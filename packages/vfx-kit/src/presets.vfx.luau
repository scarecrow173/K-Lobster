--!strict

local VfxKit = if script then require(script.Parent) else require("../src")

local white = { red = 1, green = 1, blue = 1 }
local amber = { red = 1, green = 0.62, blue = 0.18 }
local ember = { red = 1, green = 0.2, blue = 0.03 }

local presets: { [string]: VfxKit.VfxPreset } = {
	spark_flash = {
		textureAssetKey = "assets/vfx/pipeline_probe_spark.svg",
		rate = 0,
		burstCount = 24,
		lifetime = { min = 0.18, max = 0.42 },
		speed = { min = 12, max = 24 },
		sizeSequence = {
			{ time = 0, value = 0.25 },
			{ time = 0.25, value = 1 },
			{ time = 1, value = 0 },
		},
		transparencySequence = {
			{ time = 0, value = 0 },
			{ time = 0.7, value = 0.2 },
			{ time = 1, value = 1 },
		},
		colorSequence = {
			{ time = 0, color = white },
			{ time = 1, color = amber },
		},
		lightEmission = 0.8,
	},
	ember_loop = {
		textureAssetKey = "assets/vfx/pipeline_probe_spark.svg",
		rate = 18,
		burstCount = 0,
		lifetime = { min = 0.8, max = 1.6 },
		speed = { min = 1, max = 2.5 },
		sizeSequence = {
			{ time = 0, value = 0.15 },
			{ time = 0.2, value = 0.45 },
			{ time = 1, value = 0 },
		},
		transparencySequence = {
			{ time = 0, value = 0.55 },
			{ time = 0.25, value = 0.15 },
			{ time = 1, value = 1 },
		},
		colorSequence = {
			{ time = 0, color = ember },
			{ time = 1, color = amber },
		},
		lightEmission = 0.9,
	},
}

return table.freeze(presets)
