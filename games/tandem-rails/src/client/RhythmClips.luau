--!strict
-- Diagnostic percussion only. Impact estimates measured in 5 ms windows.
return {
	downbeat = { asset = "rbxasset://sounds/action_jump_land.mp3", impact = 0.045, rate = 0.8, gain = 0.14, voices = 2 },
	backbeat = { asset = "rbxasset://sounds/action_jump.mp3", impact = 0.1, rate = 1.8, gain = 0.08, voices = 3 },
	echo = { asset = "rbxasset://sounds/action_jump_land.mp3", impact = 0.045, rate = 1.5, gain = 0.21, voices = 4 },
	beat = { asset = "rbxasset://sounds/volume_slider.ogg", impact = 0, rate = 1, gain = 0.08, voices = 12 },
	-- Equal 40 ms attacks leave 10 ms slack after a +100 ms hit and 50 ms scheduling lead.
	left = { asset = "rbxasset://sounds/action_jump_land.mp3", impact = 0.045, rate = 1.125, gain = 0.15, voices = 5 },
	right = { asset = "rbxasset://sounds/action_jump.mp3", impact = 0.1, rate = 2.5, gain = 0.15, voices = 5 },
}
