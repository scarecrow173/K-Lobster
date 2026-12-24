--!strict
local grades: { [string]: Color3 } = {
	PERFECT = Color3.fromHex("ffe371"),
	GREAT = Color3.fromHex("71ffba"),
	GOOD = Color3.fromHex("93c6ff"),
	MISS = Color3.fromHex("ff94a4"),
}
return table.freeze(grades)
