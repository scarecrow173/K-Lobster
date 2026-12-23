--!strict
-- The standard character jump consumes ButtonA, even while the rhythm HUD owns the pad.
local sides: { [string]: number } = { Gamepad1 = 1, Gamepad2 = 2 }
local controls: { [string]: string } = { ButtonA = "A", DPadLeft = "L", DPadRight = "R" }

return function(pad: string, key: string, processed: boolean, uiActive: boolean): (number?, string?)
	local side, control = sides[pad], controls[key]
	if not side or not control or uiActive or (processed and control ~= "A") then
		return nil, nil
	end
	return side, control
end
