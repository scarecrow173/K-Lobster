--!strict
-- Studio Play / Client. Play eight successful bars and then miss eight.
-- Sample real players and the HUD after each fade. Leave the lobby idle.
local run = game:GetService("RunService")
assert(run:IsStudio() and run:IsClient(), "Use Studio Play / Client")
local storage = game:GetService("ReplicatedStorage")
local gui = game:GetService("Players").LocalPlayer.PlayerGui
local sound = game:GetService("SoundService")
local json = game:GetService("HttpService")
local agent = storage:WaitForChild("__K_LOBSTER_AGENT", 5) :: BindableFunction
local port = storage:WaitForChild("RhythmSession", 5) :: BindableFunction
local function observe()
	return agent:Invoke("observe").states.rhythm
end
assert(observe().status == "Idle", "Return to the mode menu before checking the mix")
local id = json:GenerateGUID(false)
local session = require(storage.Shared.RhythmSession)
local ref = session(require(storage.ActionBus), require(storage.ActionBus.InputJournal), {
	variant = "G-2",
	song = "g2",
	controllers = { Front = "cpu", Rear = "cpu" },
})
local clock = ref.round.clock
for tick = 0, math.ceil(clock.time(32) * 120) - 1 do
	ref.step(tick / 120)
end
local trial = {
	variant = "G-2",
	song = "g2",
	controllers = { Front = "recorded", Rear = "recorded" },
	recording = ref.result().acceptedInputs,
}
assert(port:Invoke("start", id, trial), "Failed to start the mix check")
local function verify()
	local rows = {}
	local deadline = os.clock() + 55
	for i, expected in { 1, 2, 3, 2, 1 } do
		local target = clock.time((i - 1) * 16 + 2)
		local frame
		repeat
			run.RenderStepped:Wait()
			frame = observe()
			assert(os.clock() < deadline and frame.status ~= "Idle", "Mix check stopped before phrase " .. i)
		until frame.elapsed and frame.elapsed >= target
		assert(frame.layers == expected, "Unexpected layer count in phrase " .. i)
		local voices = sound.RhythmAudio
		local track = gui.RhythmTrial.Track
		local gain = voices.core.Volume
		assert(gain > 0, "Core muted")
		local levels = {}
		for layer, name in { "core", "body", "spark" } do
			local player = voices[name]
			local audible = layer <= expected
			local shown = track["Layer" .. layer].BackgroundTransparency == 0
			assert(shown == audible, "HUD mismatch at " .. name)
			assert(player.Volume == (if audible then gain else 0), "Wrong gain on " .. name)
			assert(player.IsPlaying and math.abs(player.TimePosition - frame.elapsed) < 0.1, "Off-clock stem " .. name)
			table.insert(levels, math.round(player.Volume * 100) / 100)
		end
		table.insert(rows, { t = frame.elapsed, layers = expected, gains = levels })
	end
	return json:JSONEncode(rows)
end
local ok, result = pcall(verify)
port:Invoke("cancel", id)
local stopBy = os.clock() + 5
while observe().status ~= "Idle" and os.clock() < stopBy do
	run.RenderStepped:Wait()
end
assert(ok, tostring(result))
assert(observe().status == "Idle", "Mix check did not return to the lobby")
return result
