--!strict

local VfxKit = require(script.Parent)

local Runner = {}

local function numberSequence(points: { VfxKit.CurvePoint }): NumberSequence
	local keypoints = table.create(#points)
	for index, point in points do
		keypoints[index] = NumberSequenceKeypoint.new(point.time, point.value)
	end
	return NumberSequence.new(keypoints)
end

local function colorSequence(points: { VfxKit.ColorPoint }): ColorSequence
	local keypoints = table.create(#points)
	for index, point in points do
		keypoints[index] =
			ColorSequenceKeypoint.new(point.time, Color3.new(point.color.red, point.color.green, point.color.blue))
	end
	return ColorSequence.new(keypoints)
end

function Runner.createEmitter(preset: VfxKit.VfxPreset, textureId: string): ParticleEmitter
	local issues = VfxKit.validatePreset(preset)
	assert(#issues == 0, table.concat(issues, "; "))
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = textureId
	emitter.Rate = preset.rate or 0
	emitter.Lifetime = NumberRange.new(preset.lifetime.min, preset.lifetime.max)
	emitter.Speed = NumberRange.new(preset.speed.min, preset.speed.max)
	emitter.Size = numberSequence(preset.sizeSequence)
	emitter.Transparency = numberSequence(preset.transparencySequence)
	emitter.Color = colorSequence(preset.colorSequence)
	emitter.LightEmission = preset.lightEmission or 0
	emitter.Enabled = emitter.Rate > 0
	return emitter
end

function Runner.run(
	preset: VfxKit.VfxPreset,
	parent: Instance,
	textureId: string,
	duration: number?
): (ParticleEmitter, () -> ())
	local emitter = Runner.createEmitter(preset, textureId)
	emitter.Parent = parent
	local burst = preset.burstCount or 0
	if burst > 0 then
		emitter:Emit(burst)
	end
	local activeTime = math.max(duration or preset.lifetime.max, 0)
	emitter.Enabled = emitter.Rate > 0 and activeTime > 0
	local destroyed = false
	local function cleanup()
		if not destroyed then
			destroyed = true
			emitter:Destroy()
		end
	end
	if activeTime > 0 then
		task.delay(activeTime, function()
			if not destroyed then
				emitter.Enabled = false
			end
		end)
	end
	task.delay(activeTime + preset.lifetime.max, cleanup)
	return emitter, cleanup
end

return table.freeze(Runner)
