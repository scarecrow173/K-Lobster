--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.GameConfig)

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

	self.stats = label(self.gui, "Stats", UDim2.fromScale(0.015, 0.025), UDim2.fromScale(0.28, 0.11), 330, 110, 24)
	self.role = label(self.gui, "Role", UDim2.fromScale(0.38, 0.025), UDim2.fromScale(0.24, 0.07), 300, 70, 28)
	self.modeLabel = label(self.gui, "Mode", UDim2.fromScale(0.38, 0.098), UDim2.fromScale(0.24, 0.05), 300, 50, 18)
	self.hint = label(self.gui, "Hint", UDim2.fromScale(0.68, 0.025), UDim2.fromScale(0.305, 0.13), 380, 125, 20)
	self.fork = label(self.gui, "Fork", UDim2.fromScale(0.3, 0.79), UDim2.fromScale(0.4, 0.065), 430, 65, 26)
	self.fork.BackgroundColor3 = Color3.fromRGB(18, 62, 70)
	self.fork.Visible = false
	self.ping = label(self.gui, "Ping", UDim2.fromScale(0.3, 0.16), UDim2.fromScale(0.4, 0.09), 500, 90, 38)
	self.ping.BackgroundColor3 = Color3.fromRGB(255, 110, 30)
	self.ping.Visible = false
	self.result = label(self.gui, "Result", UDim2.fromScale(0.225, 0.28), UDim2.fromScale(0.55, 0.24), 520, 220, 34)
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
	self.switchAction = "StartRoutes"
	self.modeSwitch = button(
		self.gui,
		"ModeSwitch",
		UDim2.fromScale(0.325, 0.55),
		UDim2.fromScale(0.35, 0.075),
		340,
		74,
		function()
			self.dispatch(self.switchAction)
		end
	)
	self.modeSwitch.Visible = false
	self.classicChoice = button(
		self.gui,
		"ClassicChoice",
		UDim2.fromScale(0.2, 0.55),
		UDim2.fromScale(0.27, 0.075),
		280,
		74,
		function()
			self.dispatch("StartClassic")
		end
	)
	self.classicChoice.Text = "通常モード"
	self.classicChoice.Visible = false
	self.choiceTitle =
		label(self.gui, "ChoiceTitle", UDim2.fromScale(0.225, 0.28), UDim2.fromScale(0.55, 0.1), 520, 95, 30)
	self.choiceTitle.BackgroundColor3 = Color3.fromRGB(18, 48, 32)
	self.choiceTitle.Visible = false
	self.choiceGuide =
		label(self.gui, "ChoiceGuide", UDim2.fromScale(0.225, 0.4), UDim2.fromScale(0.55, 0.11), 520, 105, 20)
	self.choiceGuide.BackgroundColor3 = Color3.fromRGB(18, 32, 48)
	self.choiceGuide.Visible = false

	self.actionButtons = {}
	for index = 1, 5 do
		local item = button(
			self.gui,
			`Action{index}`,
			UDim2.fromScale(0.02 + (index - 1) * 0.125, 0.88),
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

local function actionText(role: string): ({ string }, { string }, string)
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
	return {}, {}, "観戦中: 操作はありません"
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

function Hud.update(self: any, snapshot: any)
	if self.lastLives ~= nil and snapshot.lives < self.lastLives then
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
	self.stats.Text = string.format(
		"ライフ %d   コイン %d\nスコア %d   残り %.0f秒\nクールダウン %.1f",
		snapshot.lives,
		snapshot.coins,
		snapshot.score,
		math.max(0, Config.Duration - snapshot.elapsed),
		snapshot.cooldownTimer
	)
	local botText = if snapshot.solo then " + BOT" else ""
	self.role.Text = `{snapshot.role}{botText}`
	self.swapButton.Visible = snapshot.solo
	if snapshot.mode == "Routes" then
		self.modeLabel.Text =
			string.format("分岐モード\n連携 %d  ボーナス %d", snapshot.combo, snapshot.bonusScore)
		self.modeLabel.TextColor3 = Color3.fromRGB(96, 231, 218)
	else
		self.modeLabel.Text = "通常モード"
		self.modeLabel.TextColor3 = Color3.new(1, 1, 1)
	end
	local actions, labelsText, hintText = actionText(snapshot.role)
	self.actions = actions
	self.hint.Text = string.format(
		"%s\n現在レーン: %s / レーン表記は進行方向基準",
		hintText,
		laneName(math.round(snapshot.lanePosition))
	)
	local running = snapshot.status == "Running"
	local choosing = snapshot.status == "Choosing"
	for index, item in self.actionButtons do
		local action = actions[index]
		item.Visible = running and action ~= nil
		if action then
			item.Text = labelsText[index]
		end
	end
	self.restartButton.Visible = not choosing
	self.hint.Visible = not choosing
	self.modeLabel.Visible = not choosing
	self.stats.Visible = not choosing
	if not running then
		self.ping.Visible = false
	end
	local showFork = snapshot.mode == "Routes"
		and snapshot.role == "Front"
		and running
		and (snapshot.returnAt ~= nil or (snapshot.nextLane ~= nil and snapshot.bonusLane ~= nil))
	self.fork.Visible = showFork
	if showFork then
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
	local canChooseMode = snapshot.role == "Front" or (snapshot.solo and snapshot.role == "Rear")
	if choosing then
		self.result.Visible = false
		self.choiceTitle.Visible = true
		self.choiceGuide.Visible = true
		self.choiceTitle.Text = "モード選択"
		if canChooseMode then
			self.choiceGuide.Text = "通常: コインを集める\n分岐: 合図で連携しボーナス"
		elseif snapshot.role == "Rear" then
			self.choiceGuide.Text = "前席がモードを選んでいます"
		else
			self.choiceGuide.Text = "モード選択を待っています"
		end
		self.classicChoice.Visible = canChooseMode
		self.modeSwitch.Visible = canChooseMode
		self.modeSwitch.Position = UDim2.fromScale(0.53, 0.55)
		self.modeSwitch.Size = UDim2.fromScale(0.27, 0.075)
		self.modeSwitch.Text = "分岐モード"
		self.switchAction = "StartRoutes"
	else
		self.choiceTitle.Visible = false
		self.choiceGuide.Visible = false
		self.classicChoice.Visible = false
		self.modeSwitch.Position = UDim2.fromScale(0.325, 0.55)
		self.modeSwitch.Size = UDim2.fromScale(0.35, 0.075)
		local ended = not running
		if ended then
			self.result.Visible = true
			self.result.Text = string.format(
				"%s\nライフ %d / コイン %d\n最終スコア %d\nR でリトライ",
				if snapshot.status == "Clear" then "ゴール！" else "失敗…",
				snapshot.lives,
				snapshot.coins,
				snapshot.score
			)
		else
			self.result.Visible = false
		end
		local canSwitchMode = ended and canChooseMode
		self.modeSwitch.Visible = canSwitchMode
		if canSwitchMode then
			if snapshot.mode == "Routes" then
				self.modeSwitch.Text = "通常モードで出発"
				self.switchAction = "StartClassic"
			else
				self.modeSwitch.Text = "分岐モードで出発"
				self.switchAction = "StartRoutes"
			end
		end
	end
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
