--!strict

return table.freeze({
	Speed = 60,
	Duration = 75,
	LaneTime = 0.25,
	LaneWidth = 10,
	Lives = 5,
	TelegraphDuration = 1.8,
	pingDuration = function(timeToImpact: number): number
		return math.max(0.75, timeToImpact)
	end,
	JumpDuration = 0.85,
	GuardDuration = 0.85,
	Cooldown = 1.1,
	BotDelay = 0.3,
	Invulnerability = 1,
	RowInterval = 3,
	ReturnDelay = 1.2,
	AttackInterval = 6,
	FirstAttackImpact = 4.5,
	CoinScore = 100,
	LifeScore = 50,
})
