--!strict

local ClientLogic = require("./ClientLogic")

return function(test)
	test("reads appended cat and spectator snapshot fields", function()
		local values = table.create(32)
		values[24] = "HybridCat"
		values[25] = -1
		values[26] = 1.25
		values[27] = 1
		values[28] = 42.5
		values[29] = 75
		values[30] = 2
		values[31] = "live"
		values[32] = "connecting"
		local extended = ClientLogic.readExtended(values)
		assert(extended.opponent == "HybridCat", "opponent is preserved")
		assert(extended.catLane == -1, "cat lane is numeric")
		assert(extended.catCooldown == 1.25, "cat cooldown is numeric")
		assert(extended.trapLane == 1, "trap lane is numeric")
		assert(extended.trapAt == 42.5, "trap time is numeric")
		assert(extended.catEnergy == 75, "cat energy is numeric")
		assert(extended.rotation == 2, "rotation is numeric")
		assert(extended.hasCatState == true, "extended snapshots are detected")
		assert(extended.spectatorKind == "live", "live spectator kind is preserved")
		assert(extended.spectatorStatus == "connecting", "live connection state is preserved")
	end)

	test("uses safe defaults for the pre-extension snapshot contract", function()
		local extended = ClientLogic.readExtended(table.create(23))
		assert(extended.opponent == "CPU", "missing opponent defaults to CPU")
		assert(extended.catLane == 0, "missing cat lane defaults to center")
		assert(extended.rotation == 0, "missing rotation defaults off")
		assert(extended.hasCatState == false, "old snapshots are detected")
		assert(extended.spectatorKind == "", "missing spectator kind means no AI stream")
		assert(extended.spectatorStatus == "", "missing spectator status stays empty")
	end)

	test("clamps rotation to the contract range", function()
		local values = table.create(30)
		values[24] = "CPU"
		values[30] = 8
		assert(ClientLogic.readExtended(values).rotation == 3, "rotation caps at 3")
		values[30] = -2
		assert(ClientLogic.readExtended(values).rotation == 0, "rotation bottoms at off")
	end)

	test("cycles spectator observation locally", function()
		assert(ClientLogic.observationAfter("cart") == "cat", "cart cycles to cat")
		assert(ClientLogic.observationAfter("cat") == "overview", "cat cycles to overview")
		assert(ClientLogic.observationAfter("overview") == "cart", "overview cycles back to cart")
	end)

	test("labels seat rotation without treating it as a camera mode", function()
		assert(ClientLogic.rotationName(0) == "OFF", "zero means rotation off")
		assert(ClientLogic.rotationName(2) == "2/3", "one through three report the rotation round")
	end)

	test("labels replay and live connection state as spectator metadata", function()
		assert(ClientLogic.spectatorLabel("replay", "") == "AIリプレイ", "replay is distinct from live inference")
		assert(ClientLogic.spectatorLabel("live", "connecting") == "LIVE AI 接続中", "connecting is visible")
		assert(ClientLogic.spectatorLabel("live", "live") == "LIVE AI 稼働中", "live inference is visible")
		assert(
			ClientLogic.spectatorLabel("live", "failed") == "LIVE AI 接続失敗",
			"connection failure is not a round loss"
		)
		assert(ClientLogic.spectatorLabel("", "") == "", "ordinary spectators have no stream label")
	end)

	test("ignores malformed spectator metadata and clears status outside live", function()
		local values = table.create(32)
		values[31] = "replay"
		values[32] = "failed"
		assert(ClientLogic.readExtended(values).spectatorStatus == "", "replay does not use live connection states")
		values[31] = "unknown"
		values[32] = "live"
		local extended = ClientLogic.readExtended(values)
		assert(extended.spectatorKind == "", "unknown stream kinds are rejected")
		assert(extended.spectatorStatus == "", "unknown stream states are rejected")
	end)

	test("cat joins are offered only when the running round has a controlled cat contract", function()
		assert(not ClientLogic.catJoinAllowed("Running", "CPU"), "a running CPU round cannot accept a manual cat")
		assert(ClientLogic.catJoinAllowed("Running", "Attacker"), "a vacant controlled cat seat can be refilled")
		assert(ClientLogic.catJoinAllowed("Clear", "CPU"), "cat can join after a CPU round ends")
	end)

	test("matches the opponent ability matrix shown to cat players", function()
		assert(#ClientLogic.catActions("CPU") == 0, "CPU cats are not manually controlled")
		assert(#ClientLogic.catActions("HybridCat") == 6, "hybrid cats expose every cat action")
		assert(not ClientLogic.catActionAllowed("CatDash", "Attacker"), "attacker cannot dash")
		assert(ClientLogic.catActionAllowed("CatPunch", "Attacker"), "attacker can punch")
		assert(ClientLogic.catActionAllowed("CatDash", "Chaser"), "chaser can dash")
		assert(not ClientLogic.catActionAllowed("CatTrap", "Chaser"), "chaser cannot trap")
		assert(#ClientLogic.catActions("Chaser") == 3, "chaser exposes movement plus dash only")
		assert(ClientLogic.catActionAllowed("CatTrap", "Director"), "director can trap")
		assert(not ClientLogic.catActionAllowed("CatTackle", "Director"), "director cannot tackle")
		assert(#ClientLogic.catActions("Director") == 3, "director exposes movement plus trap only")
	end)

	test("converts energy against the configured maximum", function()
		assert(ClientLogic.energyPercent(50, 100) == 50, "half energy becomes fifty percent")
		assert(ClientLogic.energyPercent(0.5, 100) == 0.5, "small energy does not become a full bar")
		assert(ClientLogic.energyPercent(120, 100) == 100, "energy is capped")
	end)

	test("reports results from each role perspective", function()
		assert(ClientLogic.resultTitle("Clear", "Front") == "ゴール！", "riders celebrate a clear")
		assert(ClientLogic.resultTitle("Clear", "Cat") == "逃げられた…", "cat sees a clear as prey escaping")
		assert(ClientLogic.resultTitle("Failed", "Cat") == "捕まえた！", "cat sees failure as a catch")
		assert(
			ClientLogic.resultTitle("Failed", "Spectator") == "猫が追いついた！",
			"spectator gets a neutral result"
		)
	end)
end
