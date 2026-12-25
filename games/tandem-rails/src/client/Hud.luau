--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Config = require(ReplicatedStorage.Shared.GameConfig)
local Round = require(ReplicatedStorage.Shared.Round)
local ClientLogic = require(script.Parent.ClientLogic)
local RhythmMenu = require(script.Parent.RhythmMenu)

export type Dispatch = (name: string) -> ()

local Hud = {}
Hud.__index = Hud

local function capText(instance: TextLabel | TextButton, maximum: number)
	local constraint = Instance.new("UITextSizeConstraint")
	constraint.MaxTextSize = maximum
	constraint.Parent = instance
end

local function capSize(instance: GuiObject, width: number, height: number)
	local constraint = Instance.new("UISizeConstraint")
	constraint.MaxSize = Vector2.new(width, height)
	constraint.Parent = instance
end

local function label(
	parent: Instance,
	name: string,
	position: UDim2,
	size: UDim2,
	maxWidth: number,
	maxHeight: number,
	maxText: number
): TextLabel
	local instance = Instance.new("TextLabel")
	instance.Name = name
	instance.BackgroundTransparency = 0.25
	instance.BackgroundColor3 = Color3.fromRGB(12, 15, 20)
	instance.TextColor3 = Color3.new(1, 1, 1)
	instance.Font = Enum.Font.GothamBold
	instance.TextScaled = true
	instance.Position = position
	instance.Size = size
	instance.Text = ""
	instance.Parent = parent
	capText(instance, maxText)
	capSize(instance, maxWidth, maxHeight)
	return instance
end

local function button(
	parent: Instance,
	name: string,
	position: UDim2,
	size: UDim2,
	maxWidth: number,
	maxHeight: number,
	callback: () -> ()
): TextButton
	local instance = Instance.new("TextButton")
	instance.Name = name
	instance.BackgroundColor3 = Color3.fromRGB(32, 45, 62)
	instance.TextColor3 = Color3.new(1, 1, 1)
	instance.Font = Enum.Font.GothamBold
	instance.TextScaled = true
	instance.Position = position
	instance.Size = size
	instance.AutoButtonColor = true
	instance.Parent = parent
	capText(instance, 24)
	capSize(instance, maxWidth, maxHeight)
	instance.Activated:Connect(callback)
	return instance
end

local modeChoices = {
	{ name = "ClassicChoice", action = "StartClassic", text = "通常 1", x = 0.12, y = 0.52 },
	{ name = "RoutesChoice", action = "StartRoutes", text = "分岐 2", x = 0.385, y = 0.52 },
	{ name = "PurposeChoice", action = "StartPurpose", text = "A目的 3", x = 0.65, y = 0.52 },
	{ name = "DifficultyChoice", action = "StartDifficulty", text = "B難易度 4", x = 0.25, y = 0.62 },
	{ name = "HybridChoice", action = "StartHybrid", text = "C複合 5", x = 0.52, y = 0.62 },
}

if RunService:IsStudio() then
	local classic, rides = 0, 0
	for _, item in RhythmMenu.choices do
		table.insert(modeChoices, {
			name = item.name,
			action = item.action,
			text = RhythmMenu.title(item, false),
			x = if item.ride then 0.09 + rides * 0.278 else 0.09 + classic * 0.167,
			y = if item.ride then 0.34 else 0.89,
			width = if item.ride then 0.263 else 0.152,
			maxWidth = if item.ride then 430 else 240,
		})
		if item.ride then
			rides += 1
		else
			classic += 1
		end
	end
end

local roleChoices = {
	{ name = "JoinRider", action = "JoinRider", text = "ライダー J", x = 0.12 },
	{ name = "JoinCat", action = "JoinCat", text = "猫になる C", x = 0.385 },
	{ name = "Watch", action = "Watch", text = "観戦 V", x = 0.65 },
}

local routeNames: { [string]: string } = {
	standard = "標準",
	boss = "黒ひげの大追跡",
	cupboard = "食器棚",
	shuffle = "おまかせ",
	continue = "本線のみ",
}
function Hud.setRhythmRoute(self: any, choice: string)
	local time = ""
	if choice ~= "shuffle" then
		local transport = require(ReplicatedStorage.Shared.RhythmTransport)
		local plan = transport("g2", if choice == "standard" then nil else choice)
		local seconds = math.round(plan.duration)
		time = string.format("   %d:%02d", math.floor(seconds / 60), seconds % 60)
	end
	self.routeButton.Text = "0 / R1    " .. routeNames[choice] .. time .. "    ›"
	self.rhythmGuide.Text = if choice == "standard"
		then "2D　固定練習（2台）　　3D　糸巻きリレー ／ 猫の足音（1台＋CPU・2台）"
		else "2D　楽曲あり（2台）　　3D　独立 ／ 共有（1台＋CPU・2台）"
end

function Hud.new(dispatch: Dispatch)
	local self: any = setmetatable({}, Hud)
	self.dispatch = dispatch
	self.actions = {}
	self.gui = Instance.new("ScreenGui")
	self.gui.Name = "TandemRailsHud"
	self.gui.ResetOnSpawn = false
	self.gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")

	self.damageFlash = Instance.new("Frame")
	self.damageFlash.Name = "DamageFlash"
	self.damageFlash.BackgroundColor3 = Color3.fromRGB(255, 30, 30)
	self.damageFlash.BackgroundTransparency = 0.68
	self.damageFlash.BorderSizePixel = 0
	self.damageFlash.Size = UDim2.fromScale(1, 1)
	self.damageFlash.Visible = false
	self.damageFlash.Parent = self.gui
	self.damageToken = 0
	self.lastLives = nil

	self.stats = label(self.gui, "Stats", UDim2.fromScale(0.015, 0.025), UDim2.fromScale(0.28, 0.12), 330, 120, 22)
	self.role = label(self.gui, "Role", UDim2.fromScale(0.38, 0.025), UDim2.fromScale(0.24, 0.07), 300, 70, 28)
	self.modeLabel = label(self.gui, "Mode", UDim2.fromScale(0.38, 0.098), UDim2.fromScale(0.24, 0.055), 300, 55, 17)
	self.hint = label(self.gui, "Hint", UDim2.fromScale(0.68, 0.025), UDim2.fromScale(0.305, 0.14), 380, 135, 19)
	self.fork = label(self.gui, "Fork", UDim2.fromScale(0.3, 0.79), UDim2.fromScale(0.4, 0.065), 430, 130, 22)
	self.fork.BackgroundColor3 = Color3.fromRGB(18, 62, 70)
	self.fork.Visible = false
	self.ping = label(self.gui, "Ping", UDim2.fromScale(0.3, 0.16), UDim2.fromScale(0.4, 0.085), 500, 85, 38)
	self.ping.BackgroundColor3 = Color3.fromRGB(255, 110, 30)
	self.ping.Visible = false
	self.trapWarning =
		label(self.gui, "TrapWarning", UDim2.fromScale(0.3, 0.255), UDim2.fromScale(0.4, 0.062), 430, 62, 24)
	self.trapWarning.BackgroundColor3 = Color3.fromRGB(150, 24, 28)
	self.trapWarning.Visible = false
	self.result = label(self.gui, "Result", UDim2.fromScale(0.225, 0.25), UDim2.fromScale(0.55, 0.31), 560, 280, 30)
	self.result.BackgroundColor3 = Color3.fromRGB(18, 48, 32)
	self.result.Visible = false

	self.swapButton = button(
		self.gui,
		"Swap",
		UDim2.fromScale(0.8, 0.79),
		UDim2.fromScale(0.18, 0.07),
		190,
		58,
		function()
			self.dispatch("Swap")
		end
	)
	self.swapButton.Text = "役割交代 Tab"
	self.restartButton = button(
		self.gui,
		"Restart",
		UDim2.fromScale(0.8, 0.89),
		UDim2.fromScale(0.18, 0.07),
		190,
		58,
		function()
			self.dispatch("Restart")
		end
	)
	self.restartButton.Text = "リスタート R"
	self.modeSwitch = button(
		self.gui,
		"ModeSwitch",
		UDim2.fromScale(0.325, 0.59),
		UDim2.fromScale(0.35, 0.075),
		340,
		74,
		function()
			self.dispatch("ModeMenu")
		end
	)
	self.modeSwitch.Visible = false
	self.modeButtons = {}
	for _, choice in modeChoices do
		local item = button(
			self.gui,
			choice.name,
			UDim2.fromScale(choice.x, choice.y),
			UDim2.fromScale(choice.width or 0.23, 0.065),
			choice.maxWidth or 240,
			65,
			function()
				self.dispatch(choice.action)
			end
		)
		item.Text = choice.text
		item.Visible = false
		self.modeButtons[choice.action] = item
	end

	if RunService:IsStudio() then
		self.modeButtons.StartG1X.BackgroundColor3 = Color3.fromHex("a93549")
		self.modeButtons.StartG2X.BackgroundColor3 = Color3.fromHex("9f481c")
		self.modeButtons.StartG2XRear.BackgroundColor3 = Color3.fromHex("126679")
		self.modeButtons.StartG1.BackgroundColor3 = Color3.fromRGB(16, 76, 85)
		self.modeButtons.StartG2.BackgroundColor3 = Color3.fromRGB(16, 76, 85)
		self.modeButtons.StartG1Ride.BackgroundColor3 = Color3.fromRGB(147, 44, 69)
		self.modeButtons.StartG2Ride.BackgroundColor3 = Color3.fromRGB(157, 75, 27)
		self.modeButtons.PreviewG2.BackgroundColor3 = Color3.fromRGB(84, 54, 100)
		self.routeButton = button(
			self.gui,
			"RhythmRoute",
			UDim2.fromScale(0.09, 0.957),
			UDim2.fromScale(0.29, 0.04),
			468,
			42,
			function()
				self.dispatch("CycleRhythmRoute")
			end
		)
		self.routeButton.BackgroundColor3 = Color3.fromRGB(120, 54, 36)
		self.routeButton.Visible = false
		self.rhythmGuide =
			label(self.gui, "RhythmGuide", UDim2.fromScale(0.39, 0.957), UDim2.fromScale(0.52, 0.04), 840, 42, 16)
		Hud.setRhythmRoute(self, "standard")
		self.rhythmGuide.Visible = false
	end
	self.roleButtons = {}
	for _, choice in roleChoices do
		local item = button(
			self.gui,
			choice.name,
			UDim2.fromScale(choice.x, 0.435),
			UDim2.fromScale(0.23, 0.065),
			240,
			65,
			function()
				self.dispatch(choice.action)
			end
		)
		item.Text = choice.text
		item.Visible = false
		self.roleButtons[choice.action] = item
	end
	self.nextOpponentButton = button(
		self.gui,
		"NextOpponent",
		UDim2.fromScale(0.12, 0.71),
		UDim2.fromScale(0.34, 0.065),
		330,
		65,
		function()
			self.dispatch("NextOpponent")
		end
	)
	self.nextOpponentButton.Visible = false
	self.toggleRotationButton = button(
		self.gui,
		"ToggleRotation",
		UDim2.fromScale(0.54, 0.71),
		UDim2.fromScale(0.34, 0.065),
		330,
		65,
		function()
			self.dispatch("ToggleRotation")
		end
	)
	self.toggleRotationButton.Visible = false
	self.watchAiButton = button(
		self.gui,
		"WatchAI",
		UDim2.fromScale(0.12, 0.8),
		UDim2.fromScale(0.34, 0.065),
		330,
		65,
		function()
			self.dispatch("WatchAI")
		end
	)
	self.watchAiButton.Text = "AIリプレイ P"
	self.watchAiButton.Visible = false
	self.watchLiveButton = button(
		self.gui,
		"WatchLive",
		UDim2.fromScale(0.54, 0.8),
		UDim2.fromScale(0.34, 0.065),
		330,
		65,
		function()
			self.dispatch("WatchLive")
		end
	)
	self.watchLiveButton.Text = "LIVE AI L"
	self.watchLiveButton.Visible = false
	self.exitSpectatorButton = button(
		self.gui,
		"ExitSpectator",
		UDim2.fromScale(0.22, 0.89),
		UDim2.fromScale(0.18, 0.07),
		190,
		58,
		function()
			self.dispatch("ExitSpectator")
		end
	)
	self.exitSpectatorButton.Text = "観戦終了 X"
	self.exitSpectatorButton.Visible = false
	self.watchButton = self.roleButtons.Watch

	self.choiceTitle =
		label(self.gui, "ChoiceTitle", UDim2.fromScale(0.225, 0.22), UDim2.fromScale(0.55, 0.085), 520, 85, 28)
	self.choiceTitle.BackgroundColor3 = Color3.fromRGB(18, 48, 32)
	self.choiceTitle.Visible = false
	self.choiceGuide =
		label(self.gui, "ChoiceGuide", UDim2.fromScale(0.225, 0.315), UDim2.fromScale(0.55, 0.105), 520, 100, 18)
	self.choiceGuide.BackgroundColor3 = Color3.fromRGB(18, 32, 48)
	self.choiceGuide.Visible = false
	if RunService:IsStudio() then
		self.choiceTitle.AnchorPoint, self.choiceGuide.AnchorPoint = Vector2.new(0.5, 0), Vector2.new(0.5, 0)
		self.choiceTitle.Position = UDim2.fromScale(0.5, 0.119)
		self.choiceGuide.Position = UDim2.fromScale(0.5, 0.214)
	end

	self.actionButtons = {}
	for index = 1, 7 do
		local item = button(
			self.gui,
			`Action{index}`,
			UDim2.fromScale(0.02 + (index - 1) * 0.123, 0.88),
			UDim2.fromScale(0.115, 0.09),
			135,
			75,
			function()
				local action = self.actions[index]
				if action then
					self.dispatch(action)
				end
			end
		)
		table.insert(self.actionButtons, item)
	end
	self.pingToken = 0
	return self
end

local courseLabels: { [string]: { [string]: string } } = {
	Purpose = { Risk = "挑戦", Steady = "標準", Recover = "回復" },
	Difficulty = { Risk = "上げる", Steady = "維持", Recover = "下げる" },
	Hybrid = { Risk = "挑戦", Steady = "維持", Recover = "回復" },
}

local function decisionLabels(mode: string): { [string]: string }
	return courseLabels[mode] or { Risk = "挑戦", Steady = "標準", Recover = "回復" }
end

local catLabels: { [string]: string } = {
	CatLeft = "A 左",
	CatRight = "D 右",
	CatDash = "Space ダッシュ",
	CatTackle = "Q 突進",
	CatPunch = "E パンチ",
	CatTrap = "F 罠",
}

local function catActionText(opponent: string): ({ string }, { string }, string)
	if opponent == "CPU" then
		return {}, {}, "CPU猫: 手動操作なし / ロビーではNで対手を変更"
	end
	local actions = Round.catControls(opponent)
	local labelsText: { string } = {}
	for index, action in actions do
		labelsText[index] = catLabels[action]
	end
	return actions, labelsText, "猫: A/D=移動 対手の種類で使える技が変わる"
end

local function actionText(
	role: string,
	decision: number,
	mode: string,
	opponent: string
): ({ string }, { string }, string)
	if decision > 0 then
		local course = decisionLabels(mode)
		if role == "Rear" then
			return { "Left", "Right", "PingJump", "PingGuard", "PreferRisk", "PreferSteady", "PreferRecover" },
				{
					"A 左",
					"D 右",
					"Q 跳躍合図",
					"E 防御合図",
					`1 {course.Risk}`,
					`2 {course.Steady}`,
					`3 {course.Recover}`,
				},
				"後席: 1/2/3 進路希望、Q/E 回避合図、A/D 操縦"
		end
		if role == "Front" then
			return { "Jump", "Guard", "ChooseRisk", "ChooseSteady", "ChooseRecover" },
				{ "Space 跳躍", "F 防御", `Q {course.Risk}`, `W {course.Steady}`, `E {course.Recover}` },
				"前担当: Q/W/Eで次の進路を選ぶ"
		end
	end
	if role == "Cat" then
		return catActionText(opponent)
	end
	if role == "Rear" then
		return { "Left", "Right", "PingJump", "PingGuard" },
			{ "A 進行左", "D 進行右", "1 跳躍合図", "2 防御合図" },
			"後ろ担当: A/D=進行方向基準のレーン 1/2=猫の回避合図"
	end
	if role == "Front" then
		return { "Jump", "Guard", "PingLeft", "PingCenter", "PingRight" },
			{ "Space 跳躍", "F 防御", "Q 左", "W 中央", "E 右" },
			"前担当: Space=跳躍 F=防御 Q/W/E=進路合図"
	end
	return {}, {}, "観戦中: V=視点切替 J/C=参加"
end

local function laneName(lane: number): string
	if lane < 0 then
		return "進行左"
	end
	if lane > 0 then
		return "進行右"
	end
	return "中央"
end

local function shortLaneName(lane: number): string
	if lane < 0 then
		return "左"
	end
	if lane > 0 then
		return "右"
	end
	return "中央"
end

local function isDefense(text: string): boolean
	return text == "ジャンプ！" or text == "ガード！"
end

local function modeDisplayName(mode: string): string
	if mode == "Routes" then
		return "分岐モード"
	end
	if mode == "Purpose" then
		return "A 目的別"
	end
	if mode == "Difficulty" then
		return "B 難易度"
	end
	if mode == "Hybrid" then
		return "C 複合"
	end
	return "通常モード"
end

local function courseDisplayName(mode: string, course: string): string
	local labels = courseLabels[mode]
	if labels ~= nil and labels[course] ~= nil then
		return labels[course]
	end
	return "未選択"
end

local function roleDisplayName(role: string): string
	if role == "Cat" then
		return "猫"
	end
	if role == "Spectator" then
		return "観戦"
	end
	if role == "Front" then
		return "Front"
	end
	if role == "Rear" then
		return "Rear"
	end
	return role
end

local function projectedChoiceText(mode: string, level: number, choice: string, labelText: string): string
	local offer = Round.courseOffer(mode :: Round.Mode, level, choice)
	local difficultyLevel, rewardLevel = offer.level, offer.rewardLevel
	local reward, heals = offer.coinsPerNormalRow, offer.healingRows
	local benefit = if heals > 0 then `回復{heals}` else `+{reward}コイン`
	if mode == "Hybrid" then
		return string.format("%s Lv%d/報酬Lv%d %s", labelText, difficultyLevel, rewardLevel, benefit)
	end
	return string.format("%s Lv%d %s", labelText, difficultyLevel, benefit)
end

local function updateStats(self: any, snapshot: any, opponentText: string)
	local remaining = math.max(0, Config.Duration - snapshot.elapsed)
	if snapshot.role == "Cat" then
		local trapText = "罠なし"
		local trapRemaining = ClientLogic.trapRemaining(snapshot.elapsed, snapshot.trapAt)
		if trapRemaining ~= nil then
			trapText = string.format("罠 %s %.1f秒", shortLaneName(snapshot.trapLane), trapRemaining)
		end
		self.stats.Text = string.format(
			"エネルギー %.0f%%   クールダウン %.1f\nスコア %d   残り %.0f秒\n%s",
			ClientLogic.energyPercent(snapshot.catEnergy, Config.CatEnergyMax),
			snapshot.catCooldown,
			snapshot.score,
			remaining,
			trapText
		)
		return
	end
	if snapshot.role == "Spectator" then
		self.stats.Text = string.format(
			"ライフ %d   コイン %d\nスコア %d   残り %.0f秒\n視点 %s",
			snapshot.lives,
			snapshot.coins,
			snapshot.score,
			remaining,
			ClientLogic.observationName(snapshot.observationTarget)
		)
		return
	end
	self.stats.Text = string.format(
		"ライフ %d   コイン %d\nスコア %d   残り %.0f秒\nクールダウン %.1f / 対手 %s",
		snapshot.lives,
		snapshot.coins,
		snapshot.score,
		remaining,
		snapshot.cooldownTimer,
		opponentText
	)
end

local function updateUtilityButtons(self: any, snapshot: any, choosing: boolean)
	local participating = snapshot.role ~= "Spectator"
	local canConfigure = choosing and participating
	for _, item in self.roleButtons do
		item.Visible = choosing
	end
	for action, item in self.modeButtons do
		item.Visible = canConfigure or (choosing and RhythmMenu.actions[action] ~= nil)
	end
	if self.rhythmGuide then
		-- Studio can discover the controller after the lobby has been built.
		if choosing then
			local pad = UserInputService:GetStringForKeyCode(Enum.KeyCode.ButtonA)
			if pad ~= self.pad then
				self.pad = pad
				for _, item in RhythmMenu.choices do
					if item.pad then
						self.modeButtons[item.action].Text = RhythmMenu.title(item, pad == "ButtonCross")
					end
				end
			end
		end
		self.rhythmGuide.Visible = choosing
		self.routeButton.Visible = choosing
	end
	self.nextOpponentButton.Visible = canConfigure
	if choosing then
		self.roleButtons.JoinRider.Text = "ライダー J"
		self.roleButtons.JoinRider.Position = UDim2.fromScale(0.12, 0.435)
		self.roleButtons.JoinRider.Size = UDim2.fromScale(0.23, 0.065)
		self.roleButtons.JoinCat.Text = "猫になる C"
		self.roleButtons.JoinCat.Position = UDim2.fromScale(0.385, 0.435)
		self.roleButtons.JoinCat.Size = UDim2.fromScale(0.23, 0.065)
		self.watchButton.Text = if snapshot.role == "Spectator"
			then `視点: {ClientLogic.observationName(snapshot.observationTarget)} V`
			else "観戦 V"
		self.watchButton.Position = UDim2.fromScale(0.65, 0.435)
		self.watchButton.Size = UDim2.fromScale(0.23, 0.065)
		self.nextOpponentButton.Position = UDim2.fromScale(0.12, 0.71)
		self.nextOpponentButton.Size = UDim2.fromScale(0.34, 0.065)
		self.nextOpponentButton.Text = `対手: {ClientLogic.opponentName(snapshot.opponent)} N`
		self.toggleRotationButton.Position = UDim2.fromScale(0.54, 0.71)
		self.toggleRotationButton.Size = UDim2.fromScale(0.34, 0.065)
		self.toggleRotationButton.Text = `役割ローテ: {ClientLogic.rotationName(snapshot.rotation)} T`
		self.toggleRotationButton.Visible = canConfigure
		self.watchAiButton.Position = UDim2.fromScale(0.12, 0.8)
		self.watchAiButton.Size = UDim2.fromScale(0.34, 0.065)
		self.watchAiButton.Text = "AIリプレイ P"
		self.watchAiButton.Visible = true
		self.watchLiveButton.Position = UDim2.fromScale(0.54, 0.8)
		self.watchLiveButton.Size = UDim2.fromScale(0.34, 0.065)
		self.watchLiveButton.Text = "LIVE AI L"
		self.watchLiveButton.Visible = RunService:IsStudio()
		self.exitSpectatorButton.Visible = false
		return
	end

	local spectating = snapshot.role == "Spectator"
	local streamKind = snapshot.spectatorKind or ""
	local streaming = spectating and streamKind ~= ""
	self.watchButton.Visible = true
	if spectating then
		self.watchButton.Position = UDim2.fromScale(0.02, 0.89)
		self.watchButton.Size = UDim2.fromScale(0.18, 0.07)
		self.watchButton.Text = `視点: {ClientLogic.observationName(snapshot.observationTarget)} V`
		self.roleButtons.JoinRider.Visible = not streaming
		self.roleButtons.JoinRider.Position = UDim2.fromScale(0.22, 0.89)
		self.roleButtons.JoinRider.Size = UDim2.fromScale(0.18, 0.07)
		self.roleButtons.JoinRider.Text = "ライダー J"
		self.roleButtons.JoinCat.Visible = not streaming
			and ClientLogic.catJoinAllowed(snapshot.status, snapshot.opponent)
		self.roleButtons.JoinCat.Position = UDim2.fromScale(0.42, 0.89)
		self.roleButtons.JoinCat.Size = UDim2.fromScale(0.18, 0.07)
		self.roleButtons.JoinCat.Text = "猫になる C"
	else
		self.watchButton.Position = UDim2.fromScale(0.8, 0.69)
		self.watchButton.Size = UDim2.fromScale(0.18, 0.07)
		self.watchButton.Text = "観戦 V"
	end
	self.toggleRotationButton.Visible = false
	self.toggleRotationButton.Position = UDim2.fromScale(0.22, 0.89)
	self.toggleRotationButton.Size = UDim2.fromScale(0.18, 0.07)
	self.toggleRotationButton.Text = `ローテ: {ClientLogic.rotationName(snapshot.rotation)} T`

	local retryAvailable = streaming
		and (snapshot.status ~= "Running" or (streamKind == "live" and snapshot.spectatorStatus == "failed"))
	self.watchAiButton.Visible = streamKind == "replay" and retryAvailable
	self.watchAiButton.Position = UDim2.fromScale(0.42, 0.89)
	self.watchAiButton.Size = UDim2.fromScale(0.18, 0.07)
	self.watchAiButton.Text = "リプレイ再視聴 P"
	self.watchLiveButton.Visible = streamKind == "live" and retryAvailable
	self.watchLiveButton.Position = UDim2.fromScale(0.42, 0.89)
	self.watchLiveButton.Size = UDim2.fromScale(0.18, 0.07)
	self.watchLiveButton.Text = "LIVE再試行 L"
	self.exitSpectatorButton.Visible = streaming
	self.exitSpectatorButton.Position = UDim2.fromScale(0.22, 0.89)
	self.exitSpectatorButton.Size = UDim2.fromScale(0.18, 0.07)
end

function Hud.update(self: any, snapshot: any)
	if
		self.lastLives ~= nil
		and snapshot.lives < self.lastLives
		and (snapshot.role == "Front" or snapshot.role == "Rear")
	then
		self.damageToken += 1
		local token = self.damageToken
		self.damageFlash.Visible = true
		task.delay(0.28, function()
			if self.damageToken == token then
				self.damageFlash.Visible = false
			end
		end)
	end
	self.lastLives = snapshot.lives

	local opponentText = ClientLogic.opponentName(snapshot.opponent)
	updateStats(self, snapshot, opponentText)
	local botText = if snapshot.solo then " + BOT" else ""
	local rotationText = if snapshot.rotation > 0 then ` {ClientLogic.rotationName(snapshot.rotation)}` else ""
	self.role.Text = `{roleDisplayName(snapshot.role)}{botText}{rotationText}`
	self.swapButton.Visible = snapshot.solo and (snapshot.role == "Front" or snapshot.role == "Rear")
	if Round.isCourseMode(snapshot.mode) then
		self.modeLabel.Text = string.format(
			"%s Lv%d 区間%d/3  対手 %s\n進路 %s  連携 %d",
			modeDisplayName(snapshot.mode),
			snapshot.level,
			snapshot.segment,
			opponentText,
			courseDisplayName(snapshot.mode, snapshot.course),
			snapshot.combo
		)
		self.modeLabel.TextColor3 = Color3.fromRGB(255, 205, 90)
	elseif snapshot.mode == "Routes" then
		self.modeLabel.Text = string.format(
			"分岐モード  対手 %s\n連携 %d  ボーナス %d",
			opponentText,
			snapshot.combo,
			snapshot.bonusScore
		)
		self.modeLabel.TextColor3 = Color3.fromRGB(96, 231, 218)
	else
		self.modeLabel.Text = `通常モード\n対手 {opponentText}`
		self.modeLabel.TextColor3 = Color3.new(1, 1, 1)
	end
	local streamLabel = ClientLogic.spectatorLabel(snapshot.spectatorKind or "", snapshot.spectatorStatus or "")
	if streamLabel ~= "" then
		self.modeLabel.Text ..= `\n{streamLabel}`
	end
	local actions, labelsText, hintText =
		actionText(snapshot.role, snapshot.decision or 0, snapshot.mode, snapshot.opponent)
	self.actions = actions
	if snapshot.role == "Spectator" then
		if streamLabel ~= "" then
			hintText = `{streamLabel}: V=視点切替 X=終了`
			if snapshot.spectatorKind == "live" and snapshot.spectatorStatus == "failed" then
				hintText ..= "\n接続失敗は敗北ではありません。L=再試行"
			end
		elseif not ClientLogic.catJoinAllowed(snapshot.status, snapshot.opponent) then
			hintText = "観戦中: V=視点切替 J=ライダー参加 / 猫はラウンド後"
		end
		hintText = string.format("%s\n視点 %s", hintText, ClientLogic.observationName(snapshot.observationTarget))
	end
	local displayedLane = if snapshot.role == "Cat" then snapshot.catLane else snapshot.lanePosition
	self.hint.Text = string.format(
		"%s\n現在レーン: %s / レーン表記は進行方向基準",
		hintText,
		laneName(math.round(displayedLane))
	)
	local running = snapshot.status == "Running"
	local choosing = snapshot.status == "Choosing"
	local ended = not running and not choosing
	local spacing = math.min(0.123, 0.77 / math.max(1, #actions))
	for index, item in self.actionButtons do
		local action = actions[index]
		item.Visible = running and action ~= nil
		if action then
			item.Text = labelsText[index]
			item.Position = UDim2.fromScale(0.02 + (index - 1) * spacing, 0.88)
			item.Size = UDim2.fromScale(spacing - 0.008, 0.09)
		end
	end
	self.restartButton.Visible = not choosing and snapshot.role ~= "Spectator"
	self.hint.Visible = not choosing
	self.modeLabel.Visible = not choosing
	self.stats.Visible = not choosing
	if not running then
		self.ping.Visible = false
		self.trapWarning.Visible = false
	end
	local deciding = running and (snapshot.decision or 0) > 0
	local showFork = snapshot.mode == "Routes"
		and snapshot.role == "Front"
		and running
		and (snapshot.returnAt ~= nil or (snapshot.nextLane ~= nil and snapshot.bonusLane ~= nil))
	self.fork.Visible = deciding or showFork
	if deciding then
		self.fork.Position = UDim2.fromScale(0.22, 0.67)
		self.fork.Size = UDim2.fromScale(0.56, 0.22)
		local remaining = math.max(0, Round.decisionEnd(snapshot.decision) - snapshot.elapsed)
		self.fork.Text = string.format(
			"進路決定 残り%.1f秒\n%s\n%s\n%s\n選択 %s / 後席の希望 %s",
			remaining,
			projectedChoiceText(snapshot.mode, snapshot.level, "Risk", decisionLabels(snapshot.mode).Risk),
			projectedChoiceText(snapshot.mode, snapshot.level, "Steady", decisionLabels(snapshot.mode).Steady),
			projectedChoiceText(snapshot.mode, snapshot.level, "Recover", decisionLabels(snapshot.mode).Recover),
			courseDisplayName(snapshot.mode, snapshot.selection),
			courseDisplayName(snapshot.mode, snapshot.preference)
		)
	elseif showFork then
		self.fork.Position = UDim2.fromScale(0.3, 0.79)
		self.fork.Size = UDim2.fromScale(0.4, 0.065)
		if snapshot.returnAt ~= nil then
			self.fork.Text =
				string.format("中央へ合図！ W  残り%.1f秒", math.max(0, snapshot.returnAt - snapshot.elapsed))
		else
			local text = string.format(
				"%s +1   /   %s +1→+3",
				shortLaneName(snapshot.nextLane),
				shortLaneName(snapshot.bonusLane)
			)
			if snapshot.recoveryLane ~= nil then
				text ..= "\n" .. shortLaneName(snapshot.recoveryLane) .. " +1ライフ (合図)"
			end
			self.fork.Text = text
		end
	end

	if running then
		local trapRemaining = ClientLogic.trapRemaining(snapshot.elapsed, snapshot.trapAt)
		if trapRemaining ~= nil and snapshot.trapAt >= snapshot.elapsed - 0.4 then
			self.trapWarning.Visible = true
			local lane = shortLaneName(snapshot.trapLane)
			if snapshot.role == "Cat" then
				self.trapWarning.Text = string.format("罠設置: %s / %.1f秒", lane, trapRemaining)
				self.trapWarning.BackgroundColor3 = Color3.fromRGB(120, 70, 18)
			elseif snapshot.role == "Spectator" then
				self.trapWarning.Text = string.format("罠: %s / %.1f秒", lane, trapRemaining)
				self.trapWarning.BackgroundColor3 = Color3.fromRGB(150, 70, 24)
			else
				self.trapWarning.Text = string.format("罠！ %s / %.1f秒", lane, trapRemaining)
				self.trapWarning.BackgroundColor3 = Color3.fromRGB(170, 24, 28)
			end
		else
			self.trapWarning.Visible = false
		end
	end

	if choosing then
		self.result.Visible = false
		self.choiceTitle.Visible = true
		self.choiceGuide.Visible = true
		self.choiceTitle.Text = "コースと役職を選択"
		if snapshot.role == "Spectator" then
			self.choiceGuide.Text =
				"J ライダー / C 猫 / V 視点切替\n役職に参加するとコース・対手・ローテを選べます\nP AIリプレイ / L LIVE AI(Studio) は観戦のまま開始"
		else
			self.choiceGuide.Text =
				"J ライダー / C 猫 / V 観戦\n1-5 コース / N 対手 / T 役割ローテ\nP AIリプレイ / L LIVE AI(Studio) / タッチでも選択"
		end
		self.modeSwitch.Visible = false
	else
		self.choiceTitle.Visible = false
		self.choiceGuide.Visible = false
		if ended then
			local footer = "R リトライ / M モード選択"
			if snapshot.role == "Spectator" then
				footer = "J/Cで参加 / Vで視点切替"
				if snapshot.spectatorKind == "replay" then
					footer = "X 観戦終了 / P リプレイ再視聴"
				elseif snapshot.spectatorKind == "live" then
					footer = "X 観戦終了 / L LIVE再試行"
				end
			end
			self.result.Visible = true
			self.result.Text = string.format(
				"%s\nライフ %d / コイン %d\n最終スコア %d\n%s / 対手 %s\n%s",
				ClientLogic.resultTitle(snapshot.status, snapshot.role),
				snapshot.lives,
				snapshot.coins,
				snapshot.score,
				modeDisplayName(snapshot.mode),
				opponentText,
				footer
			)
		else
			self.result.Visible = false
		end
		self.modeSwitch.Position = UDim2.fromScale(0.325, 0.59)
		self.modeSwitch.Size = UDim2.fromScale(0.35, 0.075)
		self.modeSwitch.Visible = ended and snapshot.role ~= "Spectator"
		if ended and snapshot.role ~= "Spectator" then
			self.modeSwitch.Text = "モード選択へ M"
		end
	end
	updateUtilityButtons(self, snapshot, choosing)
	if snapshot.timeToImpact > 0 and isDefense(snapshot.pingText) then
		if self.ping.Visible then
			self.ping.Text = string.format("%s %.1f", snapshot.pingText, snapshot.timeToImpact)
		end
	end
end

function Hud.showPing(self: any, id: number, text: string, timeToImpact: number)
	if id == 0 or text == "" then
		self.pingToken += 1
		self.ping.Visible = false
		return
	end
	self.pingToken += 1
	local token = self.pingToken
	self.ping.Text = text
	self.ping.Visible = true
	local defense = isDefense(text)
	task.delay(Config.pingDuration(if defense then timeToImpact else 0), function()
		if self.pingToken == token then
			self.ping.Visible = false
		end
	end)
end

return Hud
