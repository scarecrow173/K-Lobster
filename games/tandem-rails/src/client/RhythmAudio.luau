--!strict
local Sound = game:GetService("SoundService")
local Content = game:GetService("ContentProvider")
local R = require(game:GetService("ReplicatedStorage").Shared.Rhythm)
local Arrangement = require(game:GetService("ReplicatedStorage").Shared.RhythmArrangement)
local Music = require(game:GetService("ReplicatedStorage").Shared.RhythmMusic)
local Effects = require(game:GetService("ReplicatedStorage").Shared.RhythmEffects)
local Stems = require(script.Parent.RhythmStems)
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
	local running: { AudioPlayer } = {}
	local legs = if music then music.legs else {}
	local voices: { { [string]: AudioPlayer } } = {}
	local stems: { [string]: { group: number, layer: string } } = {}
	for i, leg in legs do
		voices[i] = {}
		for layer, clip in Music.tracks[leg.song].stems do
			local key = if i == 1 then layer else layer .. i
			stems[key] = { group = i, layer = layer }
			bank[key] = { asset = clip.asset, impact = 0, rate = 1, gain = 0, voices = 1, duration = clip.duration }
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
				local stem = stems[key]
				if stem then
					voices[stem.group][stem.layer] = a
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
	local function schedule(key: string, target: number, grid: number?, voice: Effects.Voice?)
		local clip = bank[key]
		local now = position()
		local rate = if voice then voice.rate else clip.rate
		local start, hit = R.plan(now, target, clip.impact, rate, grid)
		if not start then
			return false, "late", hit, now
		end
		for _, v in pools[key] do
			if v.free <= now and not v.player.IsPlaying then
				v.player.Volume = (voice and voice.gain) or clip.gain
				v.player.PlaybackSpeed = rate
				v.player.TimePosition = 0
				v.player:Play(origin() + start)
				v.free = start + v.player.TimeLength / rate + 0.02
				return true, "scheduled", hit, now
			end
		end
		return false, "busy", hit, now
	end
	-- The two players must be able to sustain independently, even on the same clip.
	local holding: { [number]: AudioPlayer } = {}
	local function sustain(side: number, key: string?)
		local previous = holding[side]
		if previous then
			previous:Stop()
			holding[side] = nil
		end
		if key then
			local a = pools[key][side].player
			a.Looping = true
			a.TimePosition = 0
			a:Play()
			holding[side] = a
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
	local playback = Stems(legs, voices, running, arrangement)
	return {
		measure = playback.measure,
		arrange = playback.arrange,
		report = playback.report,
		start = function()
			assert(not zero, "rhythm clock already started")
			zero = Sound:GetMixerTime() + R.countIn + preroll + 1
			for _, a in running do
				a:Play(origin())
			end
			playback.start(origin())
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
