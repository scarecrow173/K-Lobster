--!strict

local fs = require("@lune/fs")

local Lobby = require("../src/server/Lobby")

return function(test)
	test("front rear and cat seats accept three participants while extra players stay spectators", function()
		local session = Lobby.new()
		assert(Lobby.joinRider(session, "p1"), "first rider joins")
		assert(Lobby.joinRider(session, "p2"), "second rider joins")
		assert(Lobby.joinCat(session, "p3"), "cat joins")
		assert(Lobby.role(session, "p1") == "Front", "first rider is front")
		assert(Lobby.role(session, "p2") == "Rear", "second rider is rear")
		assert(Lobby.role(session, "p3") == "Cat", "third player is cat")
		assert(not Lobby.joinRider(session, "p4"), "fourth rider is rejected when both rider seats are full")
		assert(not Lobby.joinCat(session, "p4"), "fourth cat is rejected when the cat seat is full")
		assert(Lobby.role(session, "p4") == "Spectator", "unseated players remain spectators")
		assert(Lobby.participantCount(session) == 3, "the live match has three participants")
	end)

	test("bot fill covers missing rider seats including a cat-only match", function()
		local soloFront = Lobby.new()
		assert(Lobby.joinRider(soloFront, "front"))
		assert(Lobby.riderBot(soloFront) == "Rear", "solo front gets a rear bot")
		assert(not Lobby.bothBots(soloFront), "solo rider does not use both bots")

		local soloRear = Lobby.new()
		assert(Lobby.joinRider(soloRear, "rear"))
		assert(Lobby.swapSoloRider(soloRear, "rear"), "solo rider can swap into the other seat")
		assert(Lobby.role(soloRear, "rear") == "Rear", "first swap moves front to rear")
		assert(Lobby.riderBot(soloRear) == "Front", "solo rear gets a front bot")

		local catOnly = Lobby.new()
		assert(Lobby.joinCat(catOnly, "cat"))
		assert(Lobby.riderBot(catOnly) == nil, "cat-only matches have no single rider bot")
		assert(Lobby.bothBots(catOnly), "cat-only matches run both rider bots")

		local pair = Lobby.new()
		assert(Lobby.joinRider(pair, "front"))
		assert(Lobby.joinRider(pair, "rear"))
		assert(Lobby.riderBot(pair) == nil, "two human riders need no bot")
		assert(not Lobby.bothBots(pair), "two human riders never use both bots")
	end)

	test("watch vacates control seats without assigning another role", function()
		local session = Lobby.new()
		assert(Lobby.joinCat(session, "cat"))
		assert(Lobby.joinRider(session, "front"))
		assert(Lobby.watch(session, "cat"), "cat can become an observer")
		assert(Lobby.role(session, "cat") == "Spectator", "watching player is a spectator")
		assert(Lobby.participantCount(session) == 1, "only the rider remains a participant")
		assert(Lobby.riderBot(session) == "Rear", "the remaining rider keeps bot fill")
		assert(not Lobby.watch(session, "cat"), "watch is idempotent for spectators")
	end)

	test("opponent rotation follows the public opponent order", function()
		local session = Lobby.new()
		assert(session.opponent == "CPU", "CPU remains the default opponent")
		local expected = { "Attacker", "Chaser", "Director", "HybridCat", "CPU" }
		for _, opponent in expected do
			assert(Lobby.nextOpponent(session) == opponent, `next opponent is {opponent}`)
		end
	end)

	test("AI replay defaults CPU lobbies to Hybrid mode and Attacker cat", function()
		local mode, opponent = Lobby.replayMatch("Classic", "CPU")
		assert(mode == "Hybrid", "CPU replay uses the Hybrid course")
		assert(opponent == "Attacker", "CPU replay uses the Attacker cat")
		local keptMode, keptOpponent = Lobby.replayMatch("Routes", "Director")
		assert(keptMode == "Routes", "explicit replay mode is preserved")
		assert(keptOpponent == "Director", "explicit replay opponent is preserved")
	end)

	test("live matches preserve the selected mode while replacing only the inert CPU cat", function()
		local mode, opponent = Lobby.liveMatch("Classic", "CPU")
		assert(mode == "Classic", "live inference keeps the selected course mode")
		assert(opponent == "Attacker", "live inference uses a controlled cat instead of CPU")
		local keptMode, keptOpponent = Lobby.liveMatch("Purpose", "Director")
		assert(keptMode == "Purpose", "explicit live mode is preserved")
		assert(keptOpponent == "Director", "explicit live opponent is preserved")
	end)

	test("three round rotation moves every participant through front rear and cat once", function()
		local session = Lobby.new()
		assert(Lobby.joinRider(session, "p1"))
		assert(Lobby.joinRider(session, "p2"))
		assert(Lobby.joinCat(session, "p3"))
		assert(Lobby.toggleRotation(session) == 1, "rotation starts at round one")

		local expected = {
			{ p1 = "Rear", p2 = "Cat", p3 = "Front", rotation = 2 },
			{ p1 = "Cat", p2 = "Front", p3 = "Rear", rotation = 3 },
			{ p1 = "Front", p2 = "Rear", p3 = "Cat", rotation = 1 },
		}
		for roundIndex, expectation in expected do
			Lobby.beginRound(session)
			assert(Lobby.finishRound(session), `round {roundIndex} rotates once`)
			assert(session.rotation == expectation.rotation, "rotation reports the next round in the cycle")
			assert(Lobby.role(session, "p1") == expectation.p1, "p1 rotates through the cycle")
			assert(Lobby.role(session, "p2") == expectation.p2, "p2 rotates through the cycle")
			assert(Lobby.role(session, "p3") == expectation.p3, "p3 rotates through the cycle")
			assert(not Lobby.finishRound(session), "the same finished round never rotates twice")
		end
	end)

	test("human cat seats never use the inert CPU opponent contract", function()
		local session = Lobby.new()
		assert(Lobby.roundOpponent(session) == "CPU", "an empty cat seat uses the CPU schedule")
		assert(Lobby.joinCat(session, "cat"), "cat joins")
		assert(session.opponent == "Attacker", "joining cat switches CPU to a controllable opponent")
		assert(Lobby.roundOpponent(session) == "Attacker", "the running round uses the controllable opponent")
		assert(Lobby.nextOpponent(session) == "Chaser", "cat occupants can choose Chaser")
		assert(Lobby.nextOpponent(session) == "Director", "cat occupants can choose Director")
		assert(Lobby.nextOpponent(session) == "HybridCat", "cat occupants can choose HybridCat")
		assert(Lobby.nextOpponent(session) == "Attacker", "CPU is skipped while a cat player is seated")
		assert(Lobby.watch(session, "cat"), "cat leaves the seat")
		assert(Lobby.roundOpponent(session) == "CPU", "an empty cat seat never produces an inactive controlled cat")
	end)

	test("rotation into the cat seat switches CPU to Attacker", function()
		local session = Lobby.new()
		assert(Lobby.joinRider(session, "front"))
		assert(Lobby.joinRider(session, "rear"))
		assert(session.opponent == "CPU", "the initial rider-only round keeps CPU")
		assert(Lobby.toggleRotation(session) == 1, "rotation starts")
		Lobby.beginRound(session)
		assert(Lobby.finishRound(session), "finished round rotates seats")
		assert(Lobby.role(session, "rear") == "Cat", "the rear rider rotates into the cat seat")
		assert(session.opponent == "Attacker", "the new cat player receives a controllable opponent")
		assert(Lobby.roundOpponent(session) == "Attacker", "the next rotated round is not inert")
	end)

	test("cat opponents cannot restart a running rider match but solo cats can", function()
		local versus = Lobby.new()
		assert(Lobby.joinRider(versus, "front"))
		assert(Lobby.joinCat(versus, "cat"))
		assert(not Lobby.restartAllowed(versus, "cat", "Running"), "the opposing cat cannot restart a running match")
		assert(not Lobby.restartAllowed(versus, "front", "Running"), "riders cannot reset an opponent's match")
		assert(Lobby.restartAllowed(versus, "cat", "Failed"), "the cat can retry after the round ends")

		local solo = Lobby.new()
		assert(Lobby.joinCat(solo, "cat"))
		assert(Lobby.restartAllowed(solo, "cat", "Running"), "a solo cat-only match keeps its retry control")
	end)

	test("snapshot schema appends opponent cat rotation and spectator fields in client order", function()
		local schema = fs.readFile("games/tandem-rails/network/tandem.blink")
		local suffix = "string, f64, f64, f64, f64, f64, u8, string, string"
		assert(
			schema:find(suffix, 1, true) ~= nil,
			"snapshot tuple ends with opponent, five cat numbers, rotation, spectator kind and spectator status"
		)
		local input = schema:match("event Input.-Data: string")
		assert(input ~= nil, "client input remains a compact action string")
	end)
end
