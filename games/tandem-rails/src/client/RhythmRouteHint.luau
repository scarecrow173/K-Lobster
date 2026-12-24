--!strict
local transport = require(game:GetService("ReplicatedStorage").Shared.RhythmTransport)
return function(clock: transport.Clock, t: number): string?
	local song, left = clock.upcoming(t)
	if not song or not left then
		return nil
	end
	local label = if song == "boss" then "大追跡へ" elseif song == "cupboard" then "食器棚へ" else "本線へ"
	return string.format("%s  あと %d 拍", label, left)
end
