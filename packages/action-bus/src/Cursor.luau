--!strict

local Cursor = {}

local hiddenCount = 0
local savedMouseIconEnabled: boolean? = nil

local function userInputService(): UserInputService
	return game:GetService("UserInputService")
end

function Cursor.hide(): () -> ()
	local service = userInputService()
	if hiddenCount == 0 then
		savedMouseIconEnabled = service.MouseIconEnabled
		service.MouseIconEnabled = false
	end
	hiddenCount += 1

	local released = false
	return function()
		if released then
			return
		end
		released = true
		hiddenCount = math.max(0, hiddenCount - 1)
		if hiddenCount == 0 then
			local original = savedMouseIconEnabled
			savedMouseIconEnabled = nil
			if original ~= nil then
				service.MouseIconEnabled = original
			end
		end
	end
end

return table.freeze(Cursor)
