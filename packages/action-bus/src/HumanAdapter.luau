--!strict

type Source = "human" | "auto" | "agent" | "replay"
type Axis = { x: number, y: number }
type ActionValue = boolean | Axis

export type Bus = {
	dispatch: (source: Source, name: string, value: ActionValue) -> boolean,
}

local HumanAdapter = {}

function HumanAdapter.bind(context: InputContext, bus: Bus): () -> ()
	assert(context ~= nil, "HumanAdapter.bind requires an InputContext")
	assert(bus ~= nil, "HumanAdapter.bind requires an ActionBus")

	local connections: { RBXScriptConnection } = {}

	local function connectAction(action: InputAction)
		local typeName = action.Type.Name
		if typeName == "Bool" then
			table.insert(
				connections,
				action.StateChanged:Connect(function(value: any)
					bus.dispatch("human", action.Name, value)
				end)
			)
		elseif typeName == "Direction2D" then
			table.insert(
				connections,
				action.StateChanged:Connect(function(value: any)
					bus.dispatch("human", action.Name, { x = value.X, y = value.Y })
				end)
			)
		end
	end

	for _, child in context:GetChildren() do
		if child:IsA("InputAction") then
			connectAction(child :: InputAction)
		end
	end

	local disconnected = false
	return function()
		if disconnected then
			return
		end
		disconnected = true
		for _, connection in connections do
			connection:Disconnect()
		end
	end
end

return table.freeze(HumanAdapter)
