--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.GameConfig)
local Round = require(ReplicatedStorage.Shared.Round)
local Spring = require(ReplicatedStorage.Packages.FractalitySpring)

export type Snapshot = {
	elapsed: number,
	receivedAt: number,
	lane: number,
	lives: number,
	coins: number,
	status: string,
	role: string,
	solo: boolean,
	attack: string,
	timeToImpact: number,
	lanePosition: number,
	jumpTimer: number,
	guardTimer: number,
	cooldownTimer: number,
	pingId: number,
	pingText: string,
	score: number,
	mode: Round.Mode,
	combo: number,
	bonusScore: number,
	returnAt: number?,
	segment: number,
	level: number,
	course: string,
	preference: string,
	selection: string,
	decision: number,
	history: string,
	opponent: string,
	catLane: number,
	catCooldown: number,
	trapLane: number,
	trapAt: number,
	catEnergy: number,
	rotation: number,
	hasCatState: boolean,
	observationTarget: string,
}

local World = {}
World.__index = World

local function part(name: string, size: Vector3, color: Color3, parent: Instance, transparency: number?): Part
	local instance = Instance.new("Part")
	instance.Name = name
	instance.Size = size
	instance.Color = color
	instance.Anchored = true
	instance.CanCollide = false
	instance.CanQuery = false
	instance.Transparency = transparency or 0
	instance.Parent = parent
	return instance
end

local function laneZ(lane: number): number
	return -lane * Config.LaneWidth
end

local function smoothstep(alpha: number): number
	alpha = math.clamp(alpha, 0, 1)
	return alpha * alpha * (3 - 2 * alpha)
end

local forkOptions = {
	{ token = "R", direction = -1, color = Color3.fromRGB(235, 75, 55), name = "Risk" },
	{ token = "S", direction = 0, color = Color3.fromRGB(65, 180, 235), name = "Steady" },
	{ token = "H", direction = 1, color = Color3.fromRGB(55, 220, 105), name = "Recover" },
}

local function directionForToken(token: string): number
	if token == "R" then
		return -1
	end
	if token == "H" then
		return 1
	end
	return 0
end

local function pathOffsetAt(history: string, time: number): number
	local offset = 0
	local index = 0
	for token in string.gmatch(history, ".") do
		index += 1
		local lockTime = Config.SegmentLocks[index]
		if lockTime ~= nil then
			local target = directionForToken(token) * 48
			local flatEnd = lockTime + 17
			local rejoinEnd = lockTime + 20
			if time >= lockTime and time < lockTime + 3 then
				offset += target * smoothstep((time - lockTime) / 3)
			elseif time >= lockTime + 3 and time < flatEnd then
				offset += target
			elseif time >= flatEnd and time < rejoinEnd then
				offset += target * (1 - smoothstep((time - flatEnd) / 3))
			end
		end
	end
	return offset
end

local function trackAngle(span: number, deltaZ: number): number
	return math.atan2(deltaZ, span)
end

function World.new(mode: Round.Mode?, history: string?)
	local self: any = setmetatable({}, World)
	self.mode = mode or "Classic"
	self.history = history or ""
	self:buildWorld()
	return self
end

function World.buildWorld(self: any)
	self.folder = Instance.new("Folder")
	self.folder.Name = "TandemRailsLocalWorld"
	self.folder.Parent = workspace
	self.rows = {}
	self.coins = {}
	self.bonusGems = {}
	self.blockers = {}
	self.recoveryPickups = {}
	self.healPickups = {}
	self.rowFolder = Instance.new("Folder")
	self.rowFolder.Name = "CourseRows"
	self.rowFolder.Parent = self.folder
	self.returnBlockers = {}
	for lane = -1, 1, 2 do
		local blocker = part(`ReturnBlocker{lane}`, Vector3.new(4, 3, 5.5), Color3.fromRGB(220, 35, 35), self.folder, 1)
		table.insert(self.returnBlockers, { part = blocker, lane = lane })
	end
	self.laneSpring = Spring.new(0.8, 7, 0, 0)
	self.catLaneSpring = Spring.new(0.8, 7, 0, 0)
	self.flash = 0
	self.lastLives = Config.Lives
	self.lastAttack = ""
	self.strike = 0
	self:buildCourse()
	self:buildCart()
	self:buildCat()
	self.trapPad = part("CatTrapPad", Vector3.new(4.8, 0.28, 5.8), Color3.fromRGB(190, 35, 35), self.folder, 1)
	self.trapTeeth = {}
	for index = 1, 3 do
		local tooth =
			part(`CatTrapTooth{index}`, Vector3.new(0.8, 1.4, 0.8), Color3.fromRGB(255, 105, 70), self.folder, 1)
		table.insert(self.trapTeeth, {
			part = tooth,
			x = (index - 2) * 1.25,
			z = if index == 2 then 0 else (index - 2) * 1.1,
		})
	end
	self.shield = part("GuardShield", Vector3.new(6, 5, 6), Color3.fromRGB(55, 170, 255), self.folder, 1)
	self.shield.Shape = Enum.PartType.Ball
end

function World.setCourse(self: any, mode: Round.Mode, history: string)
	if self.mode == mode and self.history == history then
		return
	end
	local familyChanged = Round.isCourseMode(self.mode) ~= Round.isCourseMode(mode)
	self.mode = mode
	self.history = history
	if familyChanged then
		self.folder:Destroy()
		self:buildWorld()
	else
		self:refreshRowObjects()
	end
end

function World.courseOffset(self: any, time: number): number
	if not Round.isCourseMode(self.mode) then
		return 0
	end
	return pathOffsetAt(self.history, time)
end

function World.buildStraightTrack(self: any, length: number)
	for start = 0, length - 1, 1000 do
		local span = math.min(1000, length - start)
		local centerX = 30 - start - span / 2
		for lane = -1, 1 do
			part(`Lane{lane}Strip`, Vector3.new(span, 0.18, 7.2), Color3.fromRGB(38, 43, 50), self.folder).CFrame =
				CFrame.new(centerX, -0.12, laneZ(lane))
			for side = -1, 1, 2 do
				part("Rail", Vector3.new(span, 0.32, 0.42), Color3.fromRGB(120, 125, 132), self.folder).CFrame =
					CFrame.new(centerX, 0.12, laneZ(lane) + side * 2.2)
			end
		end
	end
	for x = 20, 30 - length, -8 do
		for lane = -1, 1 do
			part("Sleeper", Vector3.new(0.8, 0.18, 6), Color3.fromRGB(76, 55, 37), self.folder).CFrame =
				CFrame.new(x, -0.02, laneZ(lane))
		end
		if x % 24 == 20 then
			part("SpeedCue", Vector3.new(1, 5, 1), Color3.fromRGB(45, 205, 230), self.folder).CFrame =
				CFrame.new(x, 2.5, laneZ(-1) + 9)
		end
	end
end

function World.buildForks(self: any)
	for junctionIndex, lockTime in Config.SegmentLocks do
		local junctionX = -lockTime * Config.Speed
		for _, option in forkOptions do
			local target = option.direction * 48
			local function addPiece(distance: number, span: number, centerOffset: number, deltaZ: number)
				local x = junctionX - distance
				local angle = trackAngle(span, deltaZ)
				local length = math.sqrt(span * span + deltaZ * deltaZ)
				local root = CFrame.new(x, -0.1, centerOffset) * CFrame.Angles(0, angle, 0)
				local tieCount = math.max(1, math.floor(span / 32))
				for tie = 1, tieCount do
					local localX = (tie - 0.5) / tieCount * span - span / 2
					part("ForkSleeper", Vector3.new(0.8, 0.18, 30), Color3.fromRGB(76, 55, 37), self.folder, 0.22).CFrame = root
						* CFrame.new(localX, 0.08, 0)
				end
				for lane = -1, 1 do
					part(
						`Fork{junctionIndex}{option.name}Lane{lane}`,
						Vector3.new(length + 0.3, 0.16, 6.8),
						Color3.fromRGB(34, 39, 45),
						self.folder,
						0.3
					).CFrame = CFrame.new(
						x,
						-0.1,
						laneZ(lane) + centerOffset
					) * CFrame.Angles(0, angle, 0)
					for side = -1, 1, 2 do
						part(
							"ForkRail",
							Vector3.new(length + 0.3, 0.28, 0.38),
							Color3.fromRGB(125, 130, 137),
							self.folder,
							0.18
						).CFrame = CFrame.new(
							x,
							0.13,
							laneZ(lane) + side * 2.2 + centerOffset
						) * CFrame.Angles(0, angle, 0)
					end
				end
			end
			for piece = 0, 8 do
				local span = 20
				local distance = (piece + 0.5) * span
				local alpha1 = smoothstep((piece * span) / 180)
				local alpha2 = smoothstep(((piece + 1) * span) / 180)
				addPiece(distance, span, target * (alpha1 + alpha2) / 2, target * (alpha2 - alpha1))
			end
			for piece = 0, 2 do
				addPiece(320 + piece * 280, 280, target, 0)
			end
			for piece = 0, 8 do
				local span = 20
				local startDistance = 1020 + piece * span
				local distance = startDistance + span / 2
				local alpha1 = smoothstep((startDistance - 1020) / 180)
				local alpha2 = smoothstep((startDistance + span - 1020) / 180)
				addPiece(distance, span, target * (1 - (alpha1 + alpha2) / 2), -target * (alpha2 - alpha1))
			end
			local gateX = junctionX - 150
			local gateZ = target * smoothstep(150 / 180)
			for side = -1, 1, 2 do
				part("CourseGatePost", Vector3.new(1.2, 9, 1.2), option.color, self.folder).CFrame =
					CFrame.new(gateX, 4.5, gateZ + side * 17)
			end
			part("CourseGateBeam", Vector3.new(1.2, 1.2, 35), option.color, self.folder).CFrame =
				CFrame.new(gateX, 9, gateZ)
			part("CourseGatePad", Vector3.new(12, 0.22, 31), option.color, self.folder, 0.55).CFrame =
				CFrame.new(gateX, 0.02, gateZ)
		end
	end
end

function World.refreshRowObjects(self: any)
	self.rowFolder:Destroy()
	self.rowFolder = Instance.new("Folder")
	self.rowFolder.Name = "CourseRows"
	self.rowFolder.Parent = self.folder
	self.rows = Round.courseRows(self.mode, self.history)
	self.coins = {}
	self.bonusGems = {}
	self.blockers = {}
	self.recoveryPickups = {}
	self.healPickups = {}
	self:buildRowObjects()
end

function World.buildRowObjects(self: any)
	for _, row in self.rows do
		local x = -row.time * Config.Speed
		local offset = self:courseOffset(row.time)
		self.blockers[row.time] = {}
		for _, lane in row.blocked do
			local blocker = part("BlockedRail", Vector3.new(4, 3, 5.5), Color3.fromRGB(220, 35, 35), self.rowFolder)
			blocker.CFrame = CFrame.new(x, 1.5, laneZ(lane) + offset)
			self.blockers[row.time][lane] = blocker
		end
		if row.heal == true then
			local heal =
				part(`HealPickup{row.time}`, Vector3.new(3, 3, 3), Color3.fromRGB(45, 235, 105), self.rowFolder)
			heal.Shape = Enum.PartType.Ball
			heal.Material = Enum.Material.Neon
			heal.CFrame = CFrame.new(x, 2.5, laneZ(row.coinLane) + offset)
			self.healPickups[row.time] = heal
		else
			local coin =
				part(`Coin{row.time}`, Vector3.new(1.4, 2.8, 0.5), Color3.fromRGB(255, 205, 35), self.rowFolder)
			coin.Shape = Enum.PartType.Cylinder
			coin.CFrame = CFrame.new(x, 2.1, laneZ(row.coinLane) + offset) * CFrame.Angles(0, 0, math.pi / 2)
			self.coins[row.time] = coin
		end
		if row.bonusLane ~= nil then
			local gem =
				part(`BonusGem{row.time}`, Vector3.new(3.4, 3.4, 3.4), Color3.fromRGB(45, 240, 255), self.rowFolder)
			gem.Shape = Enum.PartType.Ball
			gem.Material = Enum.Material.Neon
			gem.CFrame = CFrame.new(x, 2.5, laneZ(row.bonusLane) + offset)
			self.bonusGems[row.time] = gem
			local heal =
				part(`RecoveryPickup{row.time}`, Vector3.new(3, 3, 3), Color3.fromRGB(45, 235, 105), self.rowFolder, 1)
			heal.Shape = Enum.PartType.Ball
			heal.Material = Enum.Material.Neon
			heal.CFrame = CFrame.new(x, 2.5, laneZ(-row.bonusLane) + offset)
			self.recoveryPickups[row.time] = heal
		end
	end
end

function World.buildGoal(self: any)
	local goalX = -Config.Duration * Config.Speed
	for z = -1, 1, 2 do
		part("GoalPost", Vector3.new(2, 14, 2), Color3.fromRGB(35, 210, 90), self.folder).CFrame =
			CFrame.new(goalX, 7, z * (Config.LaneWidth + 8))
	end
	part("GoalBeam", Vector3.new(2, 2, Config.LaneWidth * 2 + 18), Color3.fromRGB(35, 210, 90), self.folder).CFrame =
		CFrame.new(goalX, 14, 0)
end

function World.buildCourse(self: any)
	if Round.isCourseMode(self.mode) then
		self:buildStraightTrack(Config.SegmentLocks[1] * Config.Speed + 30)
		self:buildForks()
	else
		self:buildStraightTrack(Config.Duration * Config.Speed + 100)
	end
	self:refreshRowObjects()
	self:buildGoal()
end

function World.buildCart(self: any)
	self.cart = Instance.new("Model")
	self.cart.Name = "Cart"
	self.cart.Parent = self.folder
	self.cartBody = part("Body", Vector3.new(5, 1.2, 4), Color3.fromRGB(105, 74, 45), self.cart)
	self.frontSeat = part("FrontSeat", Vector3.new(1.7, 1.5, 2.2), Color3.fromRGB(64, 46, 31), self.cart)
	self.rearSeat = part("RearSeat", Vector3.new(1.7, 1.5, 2.2), Color3.fromRGB(64, 46, 31), self.cart)
	self.wheels = {}
	for x = -1, 1, 2 do
		for z = -1, 1, 2 do
			local wheel = part("Wheel", Vector3.new(0.7, 1.2, 1.2), Color3.fromRGB(25, 25, 28), self.cart)
			wheel.Shape = Enum.PartType.Cylinder
			table.insert(self.wheels, { part = wheel, x = x * 1.6, z = z * 2.1 })
		end
	end
end

function World.buildCat(self: any)
	self.cat = Instance.new("Model")
	self.cat.Name = "GreyboxCat"
	self.cat.Parent = self.folder
	self.catBody = part("CatBody", Vector3.new(7, 6, 6), Color3.fromRGB(115, 115, 125), self.cat)
	self.catHead = part("CatHead", Vector3.new(4.8, 4.5, 5), Color3.fromRGB(135, 135, 145), self.cat)
	self.leftEar = part("LeftEar", Vector3.new(1.4, 2.2, 1.2), Color3.fromRGB(90, 90, 100), self.cat)
	self.rightEar = part("RightEar", Vector3.new(1.4, 2.2, 1.2), Color3.fromRGB(90, 90, 100), self.cat)
	self.face = part("Face", Vector3.new(0.25, 1.2, 2.6), Color3.fromRGB(28, 28, 32), self.cat)
	self.leftPaw = part("LeftPaw", Vector3.new(2.1, 4.2, 1.8), Color3.fromRGB(145, 145, 155), self.cat)
	self.rightPaw = part("RightPaw", Vector3.new(2.1, 4.2, 1.8), Color3.fromRGB(145, 145, 155), self.cat)
end

function World.poseCat(self: any, root: CFrame, attack: string, strikeAlpha: number)
	local crouch = attack == "Tackle" or attack == "CatTackle"
	local punch = attack == "Punch" or attack == "CatPunch"
	local dash = attack == "Dash" or attack == "CatDash"
	local trap = attack == "Trap" or attack == "CatTrap"
	local tackleStrike = (self.lastAttack == "Tackle" or self.lastAttack == "CatTackle") and strikeAlpha > 0
	local punchStrike = (self.lastAttack == "Punch" or self.lastAttack == "CatPunch") and strikeAlpha > 0
	local dashStrike = (self.lastAttack == "Dash" or self.lastAttack == "CatDash") and strikeAlpha > 0
	local trapStrike = (self.lastAttack == "Trap" or self.lastAttack == "CatTrap") and strikeAlpha > 0
	local lunge = if tackleStrike
		then -4 * math.sin(math.pi * strikeAlpha)
		elseif dashStrike then -6 * math.sin(math.pi * strikeAlpha)
		elseif dash then -1.5
		else 0
	local drop = if crouch or trap or trapStrike then -1.5 elseif tackleStrike or dash or dashStrike then -0.8 else 0
	local bodyColor = if crouch or tackleStrike
		then Color3.fromRGB(235, 130, 45)
		elseif punch or punchStrike then Color3.fromRGB(150, 72, 210)
		elseif dash or dashStrike then Color3.fromRGB(55, 190, 235)
		elseif trap or trapStrike then Color3.fromRGB(225, 190, 55)
		else Color3.fromRGB(115, 115, 125)
	self.catBody.Color = bodyColor
	self.catBody.CFrame = root * CFrame.new(lunge, 3 + drop, 0)
	self.catHead.CFrame = root * CFrame.new(lunge - 2.5, 6.5 + drop, 0)
	self.leftEar.CFrame = self.catHead.CFrame * CFrame.new(0, 2.8, -1.6)
	self.rightEar.CFrame = self.catHead.CFrame * CFrame.new(0, 2.8, 1.6)
	self.face.CFrame = self.catHead.CFrame * CFrame.new(-2.55, 0, 0)
	local pawY = if punch then 6.5 elseif punchStrike then 1.2 elseif trap or trapStrike then 0.8 else 2.4
	self.leftPaw.CFrame = root * CFrame.new(lunge - 3.1, 2.2 + drop, -2.5)
	self.rightPaw.CFrame = root * CFrame.new(lunge - 3.1, pawY, 2.5)
	self.rightPaw.Color = if punch or punchStrike
		then Color3.fromRGB(195, 105, 255)
		elseif dash or dashStrike then Color3.fromRGB(120, 230, 255)
		elseif trap or trapStrike then Color3.fromRGB(255, 220, 90)
		else Color3.fromRGB(145, 145, 155)
end

function World.update(self: any, snapshot: Snapshot, dt: number, camera: Camera)
	if snapshot.lives < self.lastLives and (snapshot.role == "Front" or snapshot.role == "Rear") then
		self.flash = 0.35
	end
	self.lastLives = snapshot.lives
	self.flash = math.max(0, self.flash - dt)
	if snapshot.attack ~= "" then
		self.lastAttack = snapshot.attack
	elseif self.lastAttack ~= "" and self.strike <= 0 then
		self.strike = 0.28
	end
	self.strike = math.max(0, self.strike - dt)
	local strikeAlpha = if self.strike > 0 then 1 - self.strike / 0.28 else 0
	if self.strike <= 0 and snapshot.attack == "" then
		self.lastAttack = ""
	end

	self.laneSpring:setGoal(laneZ(snapshot.lanePosition))
	local laneOffset = self.laneSpring:step(dt)
	local catLane = if snapshot.hasCatState then snapshot.catLane else snapshot.lanePosition
	self.catLaneSpring:setGoal(laneZ(catLane))
	local catLaneOffset = self.catLaneSpring:step(dt)
	local elapsed = snapshot.elapsed
	if snapshot.status == "Running" then
		elapsed += math.min(math.max(0, os.clock() - snapshot.receivedAt), 0.1)
	end
	local x = -elapsed * Config.Speed
	local pathOffset = self:courseOffset(elapsed)
	local z = laneOffset + pathOffset
	local jumpHeight = if snapshot.jumpTimer > 0
		then math.sin(math.pi * (1 - snapshot.jumpTimer / Config.JumpDuration)) * 5
		else 0
	local root = CFrame.new(x, 2.2 + jumpHeight, z)
	self.cartBody.CFrame = root
	self.frontSeat.CFrame = root * CFrame.new(-1.25, 1.1, 0)
	self.rearSeat.CFrame = root * CFrame.new(1.25, 1.1, 0)
	for _, wheel in self.wheels do
		wheel.part.CFrame = root * CFrame.new(wheel.x, -0.75, wheel.z) * CFrame.Angles(0, 0, math.pi / 2)
	end

	local catPathOffset = self:courseOffset(math.max(0, elapsed - 17 / Config.Speed))
	local catRoot = CFrame.new(x + 17, 0, catLaneOffset + catPathOffset)
	self:poseCat(catRoot, snapshot.attack, strikeAlpha)
	self.shield.CFrame = root * CFrame.new(0, 2.5, 0)
	self.shield.Transparency = if snapshot.guardTimer > 0 then 0.35 else 1

	for _, row in self.rows do
		local rowOffset = self:courseOffset(row.time)
		local coin = self.coins[row.time]
		if coin then
			coin.CFrame = CFrame.new(-row.time * Config.Speed, 2.1, laneZ(row.coinLane) + rowOffset)
				* CFrame.Angles(0, os.clock() * 4, math.pi / 2)
			coin.Transparency = if row.time < elapsed then 1 else 0
		end
		local healPickup = self.healPickups[row.time]
		if healPickup then
			healPickup.CFrame = CFrame.new(-row.time * Config.Speed, 2.5, laneZ(row.coinLane) + rowOffset)
			healPickup.Transparency = if row.time < elapsed then 1 else 0
		end
		local gem = self.bonusGems[row.time]
		if gem then
			gem.Transparency = if row.time < elapsed then 1 else 0
		end
		if row.bonusLane ~= nil then
			local recoveryLane = Round.recoveryLane(row, snapshot.lives)
			local activeRecovery = recoveryLane ~= nil and row.time >= elapsed and snapshot.status == "Running"
			local pickup = self.recoveryPickups[row.time]
			if pickup then
				pickup.Transparency = if activeRecovery then 0 else 1
			end
			for lane, blocker in self.blockers[row.time] do
				if activeRecovery and lane == recoveryLane then
					blocker.Transparency = 1
				else
					blocker.Transparency = 0
				end
			end
		end
	end

	local trapVisible = snapshot.status == "Running" and snapshot.trapAt > 0 and snapshot.trapAt >= elapsed - 0.5
	if trapVisible then
		local trapOffset = self:courseOffset(snapshot.trapAt)
		local trapRoot = CFrame.new(-snapshot.trapAt * Config.Speed, 0, laneZ(snapshot.trapLane) + trapOffset)
		local pulse = math.sin(os.clock() * 10) * 0.08
		self.trapPad.CFrame = trapRoot * CFrame.new(0, 0.18, 0)
		self.trapPad.Transparency = 0.2 + pulse
		for _, tooth in self.trapTeeth do
			tooth.part.CFrame = trapRoot * CFrame.new(tooth.x, 0.85, tooth.z) * CFrame.Angles(0, math.rad(45), 0)
			tooth.part.Transparency = 0.12 + pulse
		end
	else
		self.trapPad.Transparency = 1
		for _, tooth in self.trapTeeth do
			tooth.part.Transparency = 1
		end
	end

	local returnAt = snapshot.returnAt
	for _, item in self.returnBlockers do
		if snapshot.status == "Running" and returnAt ~= nil then
			item.part.CFrame = CFrame.new(-returnAt * Config.Speed, 1.5, laneZ(item.lane))
			item.part.Transparency = 0
		else
			item.part.Transparency = 1
		end
	end

	local cartFocus = root.Position + Vector3.new(0, 3, 0)
	local catFocus = catRoot.Position + Vector3.new(0, 4.5, 0)
	if snapshot.role == "Cat" then
		local cameraPosition = catRoot.Position + Vector3.new(13, 8, 0)
		local lookAt = catRoot.Position + Vector3.new(-10, 2.5, 0)
		camera.Focus = CFrame.new(catFocus)
		camera.CFrame = CFrame.lookAt(cameraPosition, lookAt)
	elseif snapshot.role == "Spectator" then
		local target = snapshot.observationTarget
		local center = cartFocus
		if target == "cat" then
			center = catFocus
		elseif target == "overview" then
			center = (cartFocus + catFocus) / 2
		end
		local cameraPosition
		if target == "cat" then
			cameraPosition = center + Vector3.new(14, 8, 10)
		elseif target == "overview" then
			cameraPosition = center + Vector3.new(10, 32, 34)
		else
			cameraPosition = center + Vector3.new(16, 9, 18)
		end
		camera.Focus = CFrame.new(center)
		camera.CFrame = CFrame.lookAt(cameraPosition, center)
	else
		local lookDirection = if snapshot.role == "Rear" then Vector3.xAxis else -Vector3.xAxis
		local cameraRoot = root * CFrame.new(0, 4.5, 0)
		camera.Focus = CFrame.new(cameraRoot.Position)
		camera.CFrame = CFrame.lookAt(cameraRoot.Position, cameraRoot.Position + lookDirection)
	end
	if self.flash > 0 and (snapshot.role == "Front" or snapshot.role == "Rear") then
		camera.CFrame *= CFrame.new(math.noise(os.clock() * 30) * 0.12, 0, 0)
	end
end

return World
