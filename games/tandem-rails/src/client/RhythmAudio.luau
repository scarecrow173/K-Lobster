--!strict
local Sound = game:GetService("SoundService")
local Content = game:GetService("ContentProvider")
local R = require(game:GetService("ReplicatedStorage").Shared.Rhythm)
local Arrangement = require(game:GetService("ReplicatedStorage").Shared.RhythmArrangement)
local Audio = {}
export type Clip = {
	asset: string,
	impact: number,
	rate: number,
	gain: number,
	voices: number,
	duration: number?,
	continuous: boolean?,
}
type Voice = { player: AudioPlayer, free: number }

Audio.probe = require(script.Parent.RhythmClips)

function Audio.prepare(clips: { [string]: Clip }, music: any?, arrangement: Arrangement.Arrangement?)
	local bank = table.clone(clips)
	local stems: { AudioPlayer } = {}
	local running: { AudioPlayer } = {}
	if music then
		for key, layer in music.stems do
			bank[key] =
				{ asset = layer.asset, impact = 0, rate = 1, gain = 0.74, voices = 1, duration = layer.duration }
		end
	end
	local folder = Instance.new("Folder")
	folder.Name = "RhythmAudio"
	folder.Parent = Sound
	local output = Instance.new("AudioDeviceOutput")
	output.Parent = folder
	local pools: { [string]: { Voice } } = {}
	local assets: { Instance } = {}
	local preroll = 0
	local function load()
		for key, c in bank do
			assert(c.voices >= 1 and c.voices % 1 == 0 and c.rate > 0 and c.impact >= 0 and c.gain >= 0, key)
			preroll = math.max(preroll, c.impact / c.rate)
			local pool: { Voice } = {}
			pools[key] = pool
			for _ = 1, c.voices do
				local a = Instance.new("AudioPlayer")
				a.Name = key
				a.Asset = c.asset
				if music and music.stems[key] then
					table.insert(stems, a)
				end
				a.PlaybackSpeed = c.rate
				if c.continuous then
					a.Looping = true
					a.Volume = 0
					table.insert(running, a)
				else
					a.Volume = c.gain
				end
				a.Parent = folder
				local wire = Instance.new("Wire")
				wire.SourceInstance = a
				wire.TargetInstance = output
				wire.Parent = a
				table.insert(assets, a)
				table.insert(pool, { player = a, free = -math.huge })
			end
		end
		assert(#assets > 0, "empty rhythm bank")
		Content:PreloadAsync(assets)
		local deadline = os.clock() + 5
		for key, pool in pools do
			for _, v in pool do
				local a = v.player
				while not a.IsReady and os.clock() < deadline do
					task.wait()
				end
				assert(
					a.IsReady and a.TimeLength > bank[key].impact and math.abs(a.PlaybackSpeed - bank[key].rate) < 1e-5,
					"unusable clip: " .. key .. " — check local Studio audio: " .. a.Asset
				)
				local expected = bank[key].duration
				if expected then
					assert(math.abs(a.TimeLength - expected) < 0.002, "incorrect clip duration: " .. key)
				end
			end
		end
	end
	local ok, err = pcall(load)
	if not ok then
		folder:Destroy()
		error(tostring(err))
	end
	-- A human may spend any length of time on the ready screen after preload.
	local zero: number? = nil

	local function origin(): number
		return assert(zero, "start the rhythm clock first")
	end
	local function position()
		return Sound:GetMixerTime() - origin()
	end
	local function schedule(key: string, target: number, grid: number?)
		local clip = bank[key]
		local now = position()
		local start, hit = R.plan(now, target, clip.impact, clip.rate, grid)
		if not start then
			return false, "late", hit, now
		end
		for _, v in pools[key] do
			if v.free <= now and not v.player.IsPlaying then
				v.player.TimePosition = 0
				v.player:Play(origin() + start)
				v.free = start + v.player.TimeLength / clip.rate + 0.02
				return true, "scheduled", hit, now
			end
		end
		return false, "busy", hit, now
	end
	-- The two players must be able to sustain independently, even on the same clip.
	local function sustain(side: number, active: boolean)
		local a = pools.hold[side].player
		if active then
			a.Looping = true
			a.TimePosition = 0
			a:Play()
		else
			a:Stop()
		end
	end
	local function immediate(key: string, gain: number, rate: number)
		local now = position()
		for _, v in pools[key] do
			if v.free <= now and not v.player.IsPlaying then
				local a = v.player
				a.Volume = bank[key].gain * gain
				a.PlaybackSpeed = rate
				a.TimePosition = 0
				a:Play()
				v.free = now + a.TimeLength / rate + 0.02
				return true
			end
		end
		return false
	end
	-- Long sounds start together once. Changing the mix must never seek
	-- or restart a loop, even when its gain reaches zero.
	local function mix(key: string, level: number, rate: number)
		local a = pools[key][1].player
		a.Volume = bank[key].gain * level
		a.PlaybackSpeed = rate
	end
	local previousBody, previousSpark = -1, -1
	local function arrange(t: number)
		if not arrangement then
			return
		end
		local body, spark = arrangement.gains(t)
		if previousBody ~= body then
			pools.body[1].player.Volume = bank.body.gain * body
			previousBody = body
		end
		if previousSpark ~= spark then
			pools.spark[1].player.Volume = bank.spark.gain * spark
			previousSpark = spark
		end
	end
	local spreads, drifts = {}, {}
	local interruptions = 0
	local missing, maximum, worstAt, longest, late = 0, 0, 0, 0, 0
	local function measure(t: number)
		if #stems == 0 or t < 0.2 or t > stems[1].TimeLength - 0.2 then
			return
		end
		for _, a in running do
			if not a.IsPlaying then
				interruptions += 1
			end
		end
		local first, last = math.huge, -math.huge
		for _, a in stems do
			if not a.IsPlaying then
				missing += 1
			end
			local value = a.TimePosition
			first = math.min(first, value)
			last = math.max(last, value)
		end
		local drift = math.max(math.abs(t - first), math.abs(t - last))
		table.insert(spreads, last - first)
		table.insert(drifts, drift)
		if drift > maximum then
			maximum, worstAt = drift, t
		end
		late = if drift > 0.03 then late + 1 else 0
		longest = math.max(longest, late)
	end
	local function milliseconds(seconds: number)
		return math.round(seconds * 100000) / 100
	end
	local function percentile(list: { number }, ratio: number)
		return milliseconds(list[math.ceil(#list * ratio)] or 0)
	end
	return {
		measure = measure,
		arrange = arrange,
		report = function()
			table.sort(spreads)
			table.sort(drifts)
			return {
				samples = #drifts,
				maxSpreadMs = percentile(spreads, 1),
				p95SpreadMs = percentile(spreads, 0.95),
				maxDriftMs = percentile(drifts, 1),
				p95DriftMs = percentile(drifts, 0.95),
				medianDriftMs = percentile(drifts, 0.5),
				longestOver30MsFrames = longest,
				worstAt = math.round(worstAt * 1000) / 1000,
				missing = missing,
				missingLoops = interruptions,
			}
		end,
		start = function()
			assert(not zero, "rhythm clock already started")
			arrange(0)
			zero = Sound:GetMixerTime() + R.countIn + preroll + 1
			for _, a in running do
				a:Play(origin())
			end
			for _, a in stems do
				a:Play(origin())
			end
		end,
		position = position,
		schedule = schedule,
		immediate = immediate,
		mix = mix,
		sustain = sustain,
		stop = function()
			folder:Destroy()
		end,
	}
end

return Audio
