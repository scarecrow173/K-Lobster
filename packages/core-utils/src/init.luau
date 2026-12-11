--!strict

local CoreUtils = {}

function CoreUtils.progress(completed: number, total: number): number
	if total <= 0 then
		return 0
	end
	return math.clamp(completed / total, 0, 1)
end

return table.freeze(CoreUtils)
