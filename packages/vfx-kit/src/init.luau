--!strict

export type Range = { min: number, max: number }
export type CurvePoint = { time: number, value: number }
export type Color = { red: number, green: number, blue: number }
export type ColorPoint = { time: number, color: Color }
export type VfxPreset = {
	textureAssetKey: string,
	lifetime: Range,
	speed: Range,
	sizeSequence: { CurvePoint },
	transparencySequence: { CurvePoint },
	colorSequence: { ColorPoint },
	rate: number?,
	burstCount: number?,
	lightEmission: number?,
}

local VfxKit = {}

local function finite(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function validateRange(value: any, path: string, issues: { string })
	if type(value) ~= "table" or not finite(value.min) or not finite(value.max) then
		table.insert(issues, `{path} must contain finite min and max numbers`)
		return
	end
	if value.min < 0 or value.max < value.min then
		table.insert(issues, `{path} must satisfy 0 <= min <= max`)
	end
end

local function validateCurve(value: any, path: string, issues: { string })
	if type(value) ~= "table" or #value < 2 then
		table.insert(issues, `{path} must contain at least two curve points`)
		return
	end
	local previous = -1
	for index, point in value do
		if type(point) ~= "table" or not finite(point.time) or not finite(point.value) then
			table.insert(issues, `{path}[{index}] must contain finite time and value`)
			continue
		end
		if point.time < 0 or point.time > 1 or point.time < previous then
			table.insert(issues, `{path}[{index}].time must be ordered within 0..1`)
		end
		previous = point.time
	end
	if value[1].time ~= 0 or value[#value].time ~= 1 then
		table.insert(issues, `{path} must start at time 0 and end at time 1`)
	end
end

local function validateColorSequence(value: any, path: string, issues: { string })
	if type(value) ~= "table" or #value < 2 then
		table.insert(issues, `{path} must contain at least two color points`)
		return
	end
	local previous = -1
	for index, point in value do
		local color = if type(point) == "table" then point.color else nil
		if type(point) ~= "table" or not finite(point.time) or type(color) ~= "table" then
			table.insert(issues, `{path}[{index}] must contain time and color`)
			continue
		end
		if point.time < 0 or point.time > 1 or point.time < previous then
			table.insert(issues, `{path}[{index}].time must be ordered within 0..1`)
		end
		for _, channel in { "red", "green", "blue" } do
			local component = color[channel]
			if not finite(component) or component < 0 or component > 1 then
				table.insert(issues, `{path}[{index}].color.{channel} must be within 0..1`)
			end
		end
		previous = point.time
	end
	if value[1].time ~= 0 or value[#value].time ~= 1 then
		table.insert(issues, `{path} must start at time 0 and end at time 1`)
	end
end

function VfxKit.validatePreset(preset: any): { string }
	local issues = {}
	if type(preset) ~= "table" then
		return { "preset must be a table" }
	end
	if type(preset.textureAssetKey) ~= "string" or not preset.textureAssetKey:find("%S") then
		table.insert(issues, "textureAssetKey must be a nonempty string")
	end
	validateRange(preset.lifetime, "lifetime", issues)
	validateRange(preset.speed, "speed", issues)
	validateCurve(preset.sizeSequence, "sizeSequence", issues)
	validateCurve(preset.transparencySequence, "transparencySequence", issues)
	validateColorSequence(preset.colorSequence, "colorSequence", issues)
	for _, key in { "rate", "burstCount", "lightEmission" } do
		local value = preset[key]
		if value ~= nil and (not finite(value) or value < 0) then
			table.insert(issues, `{key} must be a finite nonnegative number`)
		end
	end
	return issues
end

local function lerp(a: number, b: number, alpha: number): number
	return a + (b - a) * alpha
end

function VfxKit.sampleCurve(curve: { CurvePoint }, time: number): number
	if #curve == 0 then
		return 0
	end
	if time <= curve[1].time then
		return curve[1].value
	end
	local last = curve[#curve]
	if time >= last.time then
		return last.value
	end
	for index = 2, #curve do
		local right = curve[index]
		if time <= right.time then
			local left = curve[index - 1]
			local alpha = (time - left.time) / math.max(right.time - left.time, 1e-9)
			return lerp(left.value, right.value, alpha)
		end
	end
	return last.value
end

function VfxKit.sampleColor(sequence: { ColorPoint }, time: number): Color
	if #sequence == 0 then
		return { red = 1, green = 1, blue = 1 }
	end
	if time <= sequence[1].time then
		return table.clone(sequence[1].color)
	end
	local last = sequence[#sequence]
	if time >= last.time then
		return table.clone(last.color)
	end
	for index = 2, #sequence do
		local right = sequence[index]
		if time <= right.time then
			local left = sequence[index - 1]
			local alpha = (time - left.time) / math.max(right.time - left.time, 1e-9)
			return {
				red = lerp(left.color.red, right.color.red, alpha),
				green = lerp(left.color.green, right.color.green, alpha),
				blue = lerp(left.color.blue, right.color.blue, alpha),
			}
		end
	end
	return table.clone(last.color)
end

function VfxKit.evaluate(preset: VfxPreset, time: number): { size: number, transparency: number, color: Color }
	return {
		size = VfxKit.sampleCurve(preset.sizeSequence, time),
		transparency = VfxKit.sampleCurve(preset.transparencySequence, time),
		color = VfxKit.sampleColor(preset.colorSequence, time),
	}
end

return table.freeze(VfxKit)
