--!strict

export type Entry = {
	sequence: number,
	elapsed: number,
	role: string,
	action: string,
}

local function new()
	local entries: { Entry } = {}
	local function record(elapsed: number, role: string, action: string)
		local sequence = #entries + 1
		entries[sequence] = table.freeze({
			sequence = sequence,
			elapsed = elapsed,
			role = role,
			action = action,
		})
	end

	return {
		record = record,
		snapshot = function(): { Entry }
			return table.clone(entries)
		end,
	}
end

return table.freeze({ new = new })
