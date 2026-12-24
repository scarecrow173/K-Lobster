--!strict
local Sound = game:GetService("SoundService")
local Content = game:GetService("ContentProvider")
local R = require(game:GetService("ReplicatedStorage").Shared.Rhythm)
local Audio = {}
export type Clip = { asset: string, impact: number, rate: number, gain: number, voices: number }
type Voice = { player: AudioPlayer, free: number }

Audio.probe = require(script.Parent.RhythmClips)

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
	return {
		start = function()
			assert(not zero, "rhythm clock already started")
			zero = Sound:GetMixerTime() + R.countIn + preroll + 1
		end,
		position = position,
		schedule = schedule,
		stop = function()
			folder:Destroy()
		end,
	}
end

return Audio
