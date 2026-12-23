--!strict
local Sound = game:GetService("SoundService")
local Content = game:GetService("ContentProvider")
local R = require(game:GetService("ReplicatedStorage").Shared.Rhythm)
local Audio = {}
export type Clip = { asset: string, impact: number, rate: number, gain: number, voices: number }
type Voice = { player: AudioPlayer, free: number }

-- Diagnostic percussion only. Impact estimates measured in 5 ms windows.
Audio.probe = {
	downbeat = { asset = "rbxasset://sounds/action_jump_land.mp3", impact = 0.045, rate = 0.8, gain = 0.14, voices = 2 },
	backbeat = { asset = "rbxasset://sounds/action_jump.mp3", impact = 0.1, rate = 1.8, gain = 0.08, voices = 3 },
	echo = { asset = "rbxasset://sounds/action_jump_land.mp3", impact = 0.045, rate = 1.5, gain = 0.21, voices = 4 },
	beat = { asset = "rbxasset://sounds/volume_slider.ogg", impact = 0, rate = 1, gain = 0.08, voices = 12 },
	left = { asset = "rbxasset://sounds/action_jump_land.mp3", impact = 0.045, rate = 1, gain = 0.15, voices = 5 },
	right = { asset = "rbxasset://sounds/action_jump.mp3", impact = 0.1, rate = 1, gain = 0.15, voices = 5 },
}

function Audio.prepare(bank: { [string]: Clip })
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
				a.Asset = c.asset
				a.PlaybackSpeed = c.rate
				a.Volume = c.gain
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
					"unusable clip: " .. key
				)
			end
		end
	end
	local ok, err = pcall(load)
	if not ok then
		folder:Destroy()
		error(tostring(err))
	end
	local zero = Sound:GetMixerTime() + 2 * R.bar + preroll + 1

	local function position()
		return Sound:GetMixerTime() - zero
	end
	local function schedule(key: string, target: number, grid: number?)
		local clip = bank[key]
		local now = position()
		local start, hit = R.plan(now, target, clip.impact, clip.rate, grid)
		if not start then
			return false, "late", hit
		end
		for _, v in pools[key] do
			if v.free <= now and not v.player.IsPlaying then
				v.player.TimePosition = 0
				v.player:Play(zero + start)
				v.free = start + v.player.TimeLength / clip.rate + 0.02
				return true, "scheduled", hit
			end
		end
		return false, "busy", hit
	end
	return {
		position = position,
		schedule = schedule,
		stop = function()
			folder:Destroy()
		end,
	}
end

return Audio
