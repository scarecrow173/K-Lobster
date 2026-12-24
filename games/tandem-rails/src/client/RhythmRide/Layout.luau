--!strict
-- Cross-section at a musical instant. Every lateral offset uses the same
-- station on the course, even when one track takes the outside of a bend.
local Layout = {}

-- Single-player hits flex the ear and lift the body and its passenger.
-- The camera fit reserves the same stroke, including slight spring overshoot.
Layout.bodyLift = 0.115
Layout.riderLift = 0.16
Layout.earAngle = 0.25

-- Cart enamel, glowing notes and readable UI text use the same two hues.
Layout.paint = {
	{ shell = "cc253b", top = "f54b51", glow = "ff3248", text = "ff8a90", velvet = "f38885" },
	{ shell = "1763ab", top = "319bea", glow = "129fff", text = "80d6ff", velvet = "65c6ff" },
}
export type Paint = typeof(Layout.paint[1])

function Layout.forMode(mode: string)
	local split = mode == "G-1"
	local axle = if split then 2.5 else 3.8
	local laneX = if split then 7.5 else 9.75
	local edge = if split then laneX + axle else 13
	local inner = if split then laneX - axle else axle
	return {
		mode = mode,
		name = if split then "TwinCarts" else "SideBySide",
		split = split,
		minAspect = if split then 1.25 else 1.1,
		axle = axle,
		laneX = laneX,
		edge = edge,
		rails = { -edge, -inner, inner, edge },
		beds = if split then { -laneX, laneX } else { 0 },
		deckWidth = if split then 2 * axle else 2 * edge,
		linkWidth = if split then 2 * laneX else laneX,
	}
end

export type CrossSection = typeof(Layout.forMode("G-2"))
return Layout
