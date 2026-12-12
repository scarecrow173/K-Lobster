--!strict

local Config = require("../src/shared/Config")
local CoreUtils = require("../../../packages/core-utils/src")
type Test = (name: string, body: () -> ()) -> ()

return function(test: Test)
	test("Sandbox starts halfway through the demo", function()
		local progress = CoreUtils.progress(Config.completedSteps, Config.totalSteps)
		assert(progress == 0.5, "Sandbox should start at 50%")
	end)
end
