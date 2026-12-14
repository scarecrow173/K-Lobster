--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.GameConfig)
local Round = require(ReplicatedStorage.Shared.Round)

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
	{ name = "ClassicChoice", action = "StartClassic", text = "通常モード 1", x = 0.12, y = 0.55 },
	{ name = "RoutesChoice", action = "StartRoutes", text = "分岐モード 2", x = 0.385, y = 0.55 },
	{ name = "PurposeChoice", action = "StartPurpose", text = "A 目的別 3", x = 0.65, y = 0.55 },
	{ name = "DifficultyChoice", action = "StartDifficulty", text = "B 難易度 4", x = 0.25, y = 0.65 },
	{ name = "HybridChoice", action = "StartHybrid", text = "C 複合 5", x = 0.52, y = 0.65 },
}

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
	self.fork = label(self.gui, "Fork", UDim2.fromScale(0.3, 0.79), UDim2.fromScale(0.4, 0.065), 430, 130, 22)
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
	self.modeSwitch = button(
		self.gui,
		"ModeSwitch",
		UDim2.fromScale(0.325, 0.55),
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
			UDim2.fromScale(0.23, 0.075),
			240,
			74,
			function()
				self.dispatch(choice.action)
			end
		)
		item.Text = choice.text
		item.Visible = false
		table.insert(self.modeButtons, item)
	end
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

local courseLabels: { [string]: { [string]: string } } = {
	Purpose = { Risk = "挑戦", Steady = "標準", Recover = "回復" },
	Difficulty = { Risk = "上げる", Steady = "維持", Recover = "下げる" },
	Hybrid = { Risk = "挑戦", Steady = "維持", Recover = "回復" },
}

local function decisionLabels(mode: string): { [string]: string }
	return courseLabels[mode] or { Risk = "挑戦", Steady = "標準", Recover = "回復" }
end

local function actionText(role: string, decision: number, mode: string): ({ string }, { string }, string)
	if decision > 0 then
		local course = decisionLabels(mode)
		if role == "Rear" then
			return { "PreferRisk", "PreferSteady", "PreferRecover" },
				{ `1 {course.Risk}希望`, `2 {course.Steady}希望`, `3 {course.Recover}希望` },
				"後ろ担当: 1/2/3で進路の希望を出す"
		end
		if role == "Front" then
			return { "ChooseRisk", "ChooseSteady", "ChooseRecover" },
				{ `Q {course.Risk}`, `W {course.Steady}`, `E {course.Recover}` },
				"前担当: Q/W/Eで次の進路を選ぶ"
		end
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

local function projectedChoiceText(mode: string, level: number, choice: string, labelText: string): string
	local difficultyLevel, rewardLevel = Round.projectedLevel(mode :: Round.Mode, level, choice)
	local reward = Config.SegmentRewards[rewardLevel]
	local heals = Config.SegmentHealRows[rewardLevel]
	local benefit = if heals > 0 then `回復{heals}` else `+{reward}コイン`
	if mode == "Hybrid" then
		return string.format("%s Lv%d/報酬Lv%d %s", labelText, difficultyLevel, rewardLevel, benefit)
	end
	return string.format("%s Lv%d %s", labelText, difficultyLevel, benefit)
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
	if Round.isCourseMode(snapshot.mode) then
		self.modeLabel.Text = string.format(
			"%s Lv%d 区間%d/3\n進路 %s  連携 %d",
			modeDisplayName(snapshot.mode),
			snapshot.level,
			snapshot.segment,
			courseDisplayName(snapshot.mode, snapshot.course),
			snapshot.combo
		)
		self.modeLabel.TextColor3 = Color3.fromRGB(255, 205, 90)
	elseif snapshot.mode == "Routes" then
		self.modeLabel.Text =
			string.format("分岐モード\n連携 %d  ボーナス %d", snapshot.combo, snapshot.bonusScore)
		self.modeLabel.TextColor3 = Color3.fromRGB(96, 231, 218)
	else
		self.modeLabel.Text = "通常モード"
		self.modeLabel.TextColor3 = Color3.new(1, 1, 1)
	end
	local actions, labelsText, hintText = actionText(snapshot.role, snapshot.decision or 0, snapshot.mode)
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
	local canChooseMode = snapshot.role == "Front" or (snapshot.solo and snapshot.role == "Rear")
	if choosing then
		self.result.Visible = false
		self.choiceTitle.Visible = true
		self.choiceGuide.Visible = true
		self.choiceTitle.Text = "モード選択"
		if canChooseMode then
			self.choiceGuide.Text =
				"1 通常 / 2 分岐 / 3 A目的別 / 4 B難易度 / 5 C複合\nタッチでも選べます"
		elseif snapshot.role == "Rear" then
			self.choiceGuide.Text = "前席がモードを選んでいます"
		else
			self.choiceGuide.Text = "モード選択を待っています"
		end
		for _, item in self.modeButtons do
			item.Visible = canChooseMode
		end
		self.modeSwitch.Visible = false
	else
		self.choiceTitle.Visible = false
		self.choiceGuide.Visible = false
		for _, item in self.modeButtons do
			item.Visible = false
		end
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
			self.modeSwitch.Text = "モード選択へ M"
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
