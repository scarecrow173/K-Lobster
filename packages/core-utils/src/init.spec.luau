--!strict

local CoreUtils = require("../src")
type Test = (name: string, body: () -> ()) -> ()

return function(test: Test)
	test("returns the fraction completed", function()
		assert(CoreUtils.progress(1, 4) == 0.25, "one of four steps should report 25%")
	end)

	test("keeps progress between zero and one", function()
		assert(CoreUtils.progress(-1, 4) == 0, "negative progress should report 0%")
		assert(CoreUtils.progress(5, 4) == 1, "extra completed steps should report 100%")
	end)

	test("returns zero when there is no positive total", function()
		assert(CoreUtils.progress(1, 0) == 0, "an empty total should report 0%")
		assert(CoreUtils.progress(1, -1) == 0, "a negative total should report 0%")
	end)
end
