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
	SegmentLocks = table.freeze({ 15, 35, 55 }),
	SegmentAttackImpacts = table.freeze({ 4.5, 10.5, 19.5, 25.5, 30.5, 39.5, 45.5, 50.5, 59.5, 65.5, 70.5 }),
	SegmentRowCounts = table.freeze({ 4, 5, 6, 7, 8 }),
	SegmentPreviewWindows = table.freeze({ 1.75, 1.65, 1.55, 1.45, 1.35 }),
	SegmentRewards = table.freeze({ 1, 1, 1, 2, 3 }),
	SegmentHealRows = table.freeze({ 2, 1, 0, 0, 0 }),
	PurposeLevels = table.freeze({ Risk = 5, Steady = 3, Recover = 1 }),
	CourseDeltas = table.freeze({ Risk = 1, Steady = 0, Recover = -1 }),
	CoinScore = 100,
	LifeScore = 50,
})
