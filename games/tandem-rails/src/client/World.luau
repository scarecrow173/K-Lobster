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

function World.new(mode: Round.Mode?)
	local self: any = setmetatable({}, World)
	self.mode = mode or "Classic"
	self:buildWorld()
	return self
end

function World.buildWorld(self: any)
	self.folder = Instance.new("Folder")
	self.folder.Name = "TandemRailsLocalWorld"
	self.folder.Parent = workspace
	self.rows = Round.new(self.mode).rows
	self.coins = {}
	self.bonusGems = {}
	self.blockers = {}
	self.recoveryPickups = {}
	self.returnBlockers = {}
	for lane = -1, 1, 2 do
		local blocker = part(`ReturnBlocker{lane}`, Vector3.new(4, 3, 5.5), Color3.fromRGB(220, 35, 35), self.folder, 1)
		table.insert(self.returnBlockers, { part = blocker, lane = lane })
	end
	self.laneSpring = Spring.new(0.8, 7, 0, 0)
	self.flash = 0
	self.lastLives = Config.Lives
	self.lastAttack = ""
	self.strike = 0
	self:buildCourse()
	self:buildCart()
	self:buildCat()
	self.shield = part("GuardShield", Vector3.new(6, 5, 6), Color3.fromRGB(55, 170, 255), self.folder, 1)
	self.shield.Shape = Enum.PartType.Ball
end

function World.setMode(self: any, mode: Round.Mode)
	if self.mode == mode then
		return
	end
	self.mode = mode
	self.folder:Destroy()
	self:buildWorld()
end

function World.buildCourse(self: any)
	local length = Config.Duration * Config.Speed + 100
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
	for _, row in self.rows do
		local x = -row.time * Config.Speed
		self.blockers[row.time] = {}
		for _, lane in row.blocked do
			local blocker = part("BlockedRail", Vector3.new(4, 3, 5.5), Color3.fromRGB(220, 35, 35), self.folder)
			blocker.CFrame = CFrame.new(x, 1.5, laneZ(lane))
			self.blockers[row.time][lane] = blocker
		end
		local coin = part(`Coin{row.time}`, Vector3.new(1.4, 2.8, 0.5), Color3.fromRGB(255, 205, 35), self.folder)
		coin.Shape = Enum.PartType.Cylinder
		coin.CFrame = CFrame.new(x, 2.1, laneZ(row.coinLane)) * CFrame.Angles(0, 0, math.pi / 2)
		self.coins[row.time] = coin
		if row.bonusLane ~= nil then
			local gem =
				part(`BonusGem{row.time}`, Vector3.new(3.4, 3.4, 3.4), Color3.fromRGB(45, 240, 255), self.folder)
			gem.Shape = Enum.PartType.Ball
			gem.Material = Enum.Material.Neon
			gem.CFrame = CFrame.new(x, 2.5, laneZ(row.bonusLane))
			self.bonusGems[row.time] = gem
			local heal =
				part(`RecoveryPickup{row.time}`, Vector3.new(3, 3, 3), Color3.fromRGB(45, 235, 105), self.folder, 1)
			heal.Shape = Enum.PartType.Ball
			heal.Material = Enum.Material.Neon
			heal.CFrame = CFrame.new(x, 2.5, laneZ(-row.bonusLane))
			self.recoveryPickups[row.time] = heal
		end
	end
	local goalX = -Config.Duration * Config.Speed
	for z = -1, 1, 2 do
		part("GoalPost", Vector3.new(2, 14, 2), Color3.fromRGB(35, 210, 90), self.folder).CFrame =
			CFrame.new(goalX, 7, z * (Config.LaneWidth + 8))
	end
	part("GoalBeam", Vector3.new(2, 2, Config.LaneWidth * 2 + 18), Color3.fromRGB(35, 210, 90), self.folder).CFrame =
		CFrame.new(goalX, 14, 0)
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
	local crouch = attack == "Tackle"
	local punch = attack == "Punch"
	local tackleStrike = self.lastAttack == "Tackle" and strikeAlpha > 0
	local punchStrike = self.lastAttack == "Punch" and strikeAlpha > 0
	local lunge = if tackleStrike then -4 * math.sin(math.pi * strikeAlpha) else 0
	local drop = if crouch then -1.5 elseif tackleStrike then -0.8 else 0
	local bodyColor = if crouch or tackleStrike
		then Color3.fromRGB(235, 130, 45)
		elseif punch or punchStrike then Color3.fromRGB(150, 72, 210)
		else Color3.fromRGB(115, 115, 125)
	self.catBody.Color = bodyColor
	self.catBody.CFrame = root * CFrame.new(lunge, 3 + drop, 0)
	self.catHead.CFrame = root * CFrame.new(lunge - 2.5, 6.5 + drop, 0)
	self.leftEar.CFrame = self.catHead.CFrame * CFrame.new(0, 2.8, -1.6)
	self.rightEar.CFrame = self.catHead.CFrame * CFrame.new(0, 2.8, 1.6)
	self.face.CFrame = self.catHead.CFrame * CFrame.new(-2.55, 0, 0)
	local pawY = if punch then 6.5 elseif punchStrike then 1.2 else 2.4
	self.leftPaw.CFrame = root * CFrame.new(lunge - 3.1, 2.2 + drop, -2.5)
	self.rightPaw.CFrame = root * CFrame.new(lunge - 3.1, pawY, 2.5)
	self.rightPaw.Color = if punch or punchStrike then Color3.fromRGB(195, 105, 255) else Color3.fromRGB(145, 145, 155)
end

function World.update(self: any, snapshot: Snapshot, dt: number, camera: Camera)
	if snapshot.lives < self.lastLives then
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
	local z = self.laneSpring:step(dt)
	local elapsed = snapshot.elapsed
	if snapshot.status == "Running" then
		elapsed += math.min(math.max(0, os.clock() - snapshot.receivedAt), 0.1)
	end
	local x = -elapsed * Config.Speed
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

	local catRoot = CFrame.new(x + 17, 0, z)
	self:poseCat(catRoot, snapshot.attack, strikeAlpha)
	self.shield.CFrame = root * CFrame.new(0, 2.5, 0)
	self.shield.Transparency = if snapshot.guardTimer > 0 then 0.35 else 1

	for _, row in self.rows do
		local coin = self.coins[row.time]
		if coin then
			coin.CFrame = CFrame.new(-row.time * Config.Speed, 2.1, laneZ(row.coinLane))
				* CFrame.Angles(0, os.clock() * 4, math.pi / 2)
			coin.Transparency = if row.time < elapsed then 1 else 0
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

	local returnAt = snapshot.returnAt
	for _, item in self.returnBlockers do
		if snapshot.status == "Running" and returnAt ~= nil then
			item.part.CFrame = CFrame.new(-returnAt * Config.Speed, 1.5, laneZ(item.lane))
			item.part.Transparency = 0
		else
			item.part.Transparency = 1
		end
	end

	local lookDirection = if snapshot.role == "Rear" then Vector3.xAxis else -Vector3.xAxis
	local cameraRoot = root * CFrame.new(0, 4.5, 0)
	camera.Focus = CFrame.new(cameraRoot.Position)
	camera.CFrame = CFrame.lookAt(cameraRoot.Position, cameraRoot.Position + lookDirection)
	if self.flash > 0 then
		camera.CFrame *= CFrame.new(math.noise(os.clock() * 30) * 0.12, 0, 0)
	end
end

return World
