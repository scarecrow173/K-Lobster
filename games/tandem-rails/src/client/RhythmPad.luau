--!strict
-- The standard character jump consumes ButtonA, even while the rhythm HUD owns the pad.
local sides: { [string]: number } = { Gamepad1 = 1, Gamepad2 = 2 }
local controls: { [string]: string } = { ButtonA = "A", DPadLeft = "L", DPadRight = "R" }

local keyboard: { [string]: string } = { Space = "A", Left = "L", Right = "R", A = "L", D = "R" }

return function(
	pad: string,
	key: string,
	processed: boolean,
	uiActive: boolean,
	actionSeat: number?
): (number?, string?)
	if uiActive then
		return nil, nil
	end
	if actionSeat and pad == "Keyboard" then
		local button = keyboard[key]
		return if button then actionSeat else nil, button
	end
	local side, control = sides[pad], controls[key]
	if not side or not control or (processed and control ~= "A") then
		return nil, nil
	end
	return if actionSeat == 2 then 3 - side else side, control
end
