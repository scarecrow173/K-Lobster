--!strict
local GuiService = game:GetService("GuiService")
local shared = game:GetService("ReplicatedStorage").Shared
local R = require(shared.Rhythm)
local Transport = require(shared.RhythmTransport)
local Course = require(shared.RhythmCourse)
local Feedback = require(shared.RhythmFeedback)
local ui = require(script.Parent.Panels)
local Layout = require(script.Parent.Layout)
local label, round, ivory = ui.label, ui.round, ui.ivory
local v, xy = Vector2.new, UDim2.fromOffset
local orange, cyan, gold, violet = "ffb558", "72eeff", "ffdb94", "eab4ff"
local routeHint = require(script.Parent.Parent.RhythmRouteHint)
local grades = require(script.Parent.Parent.RhythmGrades)
local roles = { "Front", "Rear" }
local events: { [string]: string } = { hold = "保持  ", switch = "切替  ", release = "解除  " }
local awarded: { [string]: string } = {
	interlock = "交互   LINK!",
	relay = "RELAY!",
	overlap = "重ね技  LINK!",
	sync = "同期  SYNC!",
	burst = "BURST!",
}
local failures: { [string]: string } = {
	missing = "同期   未入力",
	spread = "同期   打点差",
	grade = "同期   精度不足",
	charge = "ゲージ不足",
}
local owners: { [string]: string } =
	{ agent = "AI", external = "外部", cpu = "CPU", ["fixed-policy"] = "固定", recorded = "再生" }

local function center(parent: Instance, text: string, y: number, w: number, size: number, tint: string)
	local l = label(parent, text, v(0, y), w, size, tint)
	l.TextXAlignment = Enum.TextXAlignment.Center
	return l
end

-- Anchor to the fitted line so avatar height and screen insets cannot move the
-- reading relative to its lane. Reuse one label per hand even on rapid eighths.
local function verdict(gui: ScreenGui, camera: Camera, line: BasePart, role: string, layout: Layout.CrossSection)
	local word = Instance.new("TextLabel")
	word.Name = role .. "Grade"
	word.BackgroundColor3 = Color3.fromHex("201426")
	round(word, 7)
	word.AnchorPoint = v(0.5, 0)
	word.TextScaled = true
	word.Font = Enum.Font.GothamBlack
	word.Visible = false
	local outline = Instance.new("UIStroke")
	outline.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	outline.Parent = word
	word.Parent = gui
	return function(hand: Feedback.Hand, age: number)
		local tint = grades[hand.grade]
		word.Visible = tint ~= nil and age < 0.46
		if not word.Visible then
			return
		end
		-- WorldToViewportPoint shares the DeviceSafeInsets origin of this ScreenGui.
		local point = camera:WorldToViewportPoint(line.CFrame * Vector3.new(hand.lane * layout.laneX, 0, 0))
		local right = camera:WorldToViewportPoint(line.CFrame * Vector3.new(layout.laneX, 0, 0))
		local midpoint = camera:WorldToViewportPoint(line.Position)
		local spacing = math.abs(right.X - midpoint.X) * (if layout.split then 2 else 1)
		local height = math.clamp(gui.AbsoluteSize.Y * 0.041, 18, 46)
		local accent = if hand.grade == "PERFECT" then 1.12 elseif hand.grade == "GREAT" then 1.04 else 1
		local bump = if GuiService.ReducedMotionEnabled then 0 else 0.09 * math.clamp(1 - age / 0.12, 0, 1)
		height *= accent + bump
		word.Position = xy(point.X, point.Y + height * 0.26)
		word.Size = xy(math.min(5.1 * height, 0.90 * spacing), height)
		outline.Thickness = if hand.grade == "PERFECT" then 2.6 else 1.4
		word.Text, word.TextColor3, outline.Color = hand.grade, tint, tint
		local fade = math.clamp((age - 0.36) / 0.10, 0, 1)
		word.TextTransparency, outline.Transparency = fade, fade
		word.BackgroundTransparency = 0.1 + 0.9 * fade
	end
end

local function meter(parent: Instance, tint: string)
	local rail = Instance.new("Frame")
	rail.Name = "Meter"
	rail.BackgroundColor3 = Color3.fromHex("100b1b")
	rail.Size, rail.Position = xy(202, 10), xy(17, 83)
	rail.BorderSizePixel = 0
	round(rail, 5)
	rail.Parent = parent
	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.BackgroundColor3 = Color3.fromHex(tint)
	fill.Size = UDim2.fromScale(0, 1)
	fill.BorderSizePixel = 0
	round(fill, 5)
	fill.Parent = rail
	return fill
end

return function(
	gui: ScreenGui,
	camera: Camera,
	line: BasePart,
	controllers: { [string]: string },
	stats: { points: number, links: number, burst: number, gauge: number, layers: number },
	strike: string,
	dispatch: (string) -> (),
	clock: Transport.Clock,
	course: Course.Course,
	layout: Layout.CrossSection
)
	local names = if layout.split then { "左", "右" } else { "方向", "打撃" }
	local colors = if layout.split then { Layout.paint[1].text, Layout.paint[2].text } else { orange, cyan }
	local function hint(side: number)
		if layout.split then
			return (if side == 1 then "赤  ●     " else "青  ◆     ") .. strike
		end
		return if side == 1 then "十字キー  ←  →" else "中央    " .. strike
	end
	local panel, scale = ui.cards(gui)
	local track = panel("Track", 0, 0, 228, 103)
	local title = label(track, "Tandem Rails", v(16, 6), 204, 30, ivory)
	title.Font = Enum.Font.FredokaOne
	if clock.track then
		title.Text = clock.track.title
		title.TextSize = 24
		title.Font = Enum.Font.GothamBold
	end
	local info = label(
		track,
		string.format(layout.mode .. "    /    %g BPM", 60 / clock.section(0).period),
		v(17, 44),
		201,
		16,
		gold
	)
	local measures = clock.beats / 4
	local bar = label(track, "全 " .. measures .. " 小節", v(17, 69), 201, 17, ivory)
	local layers = {}
	if clock.track then
		for i = 1, 3 do
			local indicator = Instance.new("Frame")
			indicator.Name = "Layer" .. i
			indicator.AnchorPoint = Vector2.new(0, 1)
			indicator.BackgroundColor3 = Color3.fromHex(gold)
			indicator.BorderSizePixel = 0
			indicator.Size = xy(5, i * 4 + 3)
			indicator.Position = xy(179 + 9 * i, 61)
			round(indicator, 2)
			indicator.Parent = track
			layers[i] = indicator
		end
	end
	local board = panel("Score", 1, 0, 215, 90)
	local score = center(board, "0000000", 1, 215, 42, ivory)
	score.Font = Enum.Font.GothamBlack
	local totals = center(board, "LINK  0     BURST  0", 54, 215, 17, violet)

	local seats, feedback, players, meters, captions = {}, {}, {}, {}, {}
	local verdicts = { verdict(gui, camera, line, roles[1], layout), verdict(gui, camera, line, roles[2], layout) }
	for side = 1, 2 do
		local card = panel(roles[side], side - 1, 1, 236, 108)
		seats[side] = card
		local who = label(card, "", v(16, 5), 208, 18, colors[side])
		players[side] = who
		feedback[side] = label(card, "", v(16, 30), 207, 21, ivory)
		captions[side] = label(
			card,
			if side == 1 then "共鳴     0 / 100" else "ゴールまで    " .. clock.duration .. " 秒",
			v(17, 57),
			209,
			15,
			if side == 1 then violet else gold
		)
		meters[side] = meter(card, if side == 1 then violet else gold)
	end
	local back = Instance.new("TextButton")
	back.Name = "StopRhythm"
	back.Text = "Backspace    戻る"
	back.TextColor3 = Color3.fromHex(ivory)
	back.TextSize = 16
	back.Font = Enum.Font.GothamBold
	back.Selectable = false
	back.AnchorPoint = v(1, 0)
	back.Position = UDim2.new(1, 0, 0, -48)
	back.BackgroundTransparency = 0.17
	back.BackgroundColor3 = Color3.fromHex("2c1e2a")
	round(back, 14, "e2c4a5")
	back.Activated:Connect(function()
		dispatch("StopRhythm")
	end)
	back.Parent = seats[2]

	local notice = panel("Notice", 0.5, 0, 316, 62)
	local call = center(notice, "準備中…", 10, 316, 29, ivory)
	local guide = panel("Guide", 0.5, 0.5, 654, 304)
	guide.BackgroundTransparency = 0.07
	guide.Visible = false
	local prompt = center(guide, "", 12, 654, 28, ivory)
	center(guide, "白い線に合わせよう    /    カウント 8 拍", 53, 654, 20, gold)
	local function legend(y: number, icon: string, text: string, tint: string)
		local tag = label(guide, icon, v(22, y), 126, 20, tint)
		tag.TextXAlignment = Enum.TextXAlignment.Center
		tag.BackgroundColor3 = Color3.fromHex("120e1a")
		tag.BackgroundTransparency = 0.23
		round(tag, 8)
		label(guide, text, v(167, y), 477, 21, ivory)
	end
	if layout.split then
		legend(97, "P1   ●   左", "赤い丸が来たら   " .. strike .. "   を押す", colors[1])
		legend(136, "P2   ◆   右", "青いひし形が来たら   " .. strike .. "   を押す", colors[2])
		legend(175, "金の光", "相棒から受け取って、自分の音を返す", gold)
		legend(214, "紫の鎖", "二人で同時に押してシンクロ", violet)
		legend(253, "金の太陽", "共鳴が満タンなら同時押しでバースト", gold)
	else
		legend(97, "P1   ←   →", "外側の矢印    十字キーの左右だけ", orange)
		legend(136, "P2     ◇", "中央のひし形    " .. strike .. " を押す", cyan)
		legend(175, "長い帯", "押したまま。二重矢印で反対側へ", gold)
		legend(214, "切れ目", "離す。輪付きの矢印は押し直す", gold)
		legend(253, "紫の鎖", "相棒とそろえる。丸印は方向なしで " .. strike, violet)
	end

	local result = panel("Results", 0.5, 0.5, 674, 386)
	result.BackgroundTransparency = 0.05
	result.Visible = false
	local function resize()
		local size = gui.AbsoluteSize
		local small = size.Y < 490 or size.X < 940
		local gap = if small then 10 else 22
		local showStats = not result.Visible and not (small and guide.Visible)
		track.Visible, board.Visible = showStats, showStats
		track.Position = xy(gap, math.max(12, GuiService.TopbarInset.Max.Y + 6))
		board.Position = UDim2.new(1, -gap, 0, if small then 8 else 16)
		notice.Position = UDim2.new(0.5, 0, 0, if small then 8 else 16)
		guide.Position = UDim2.fromScale(0.5, if small then 0.42 else 0.376)
		for side, card in seats do
			card.Position = UDim2.new(side - 1, if side == 1 then gap else -gap, 1, if small then -9 else -19)
		end
		scale(
			math.min(
				math.clamp(math.min(size.X / 1400, size.Y / 830), 0.68, 1.25),
				(size.X - 28) / 674,
				(size.Y - 16) / 386
			)
		)
		title.Visible = not small
		track.Size = xy(if small then 182 else 228, if small then 70 else 103)
		info.Position = xy(17, if small then 7 else 44)
		info.TextSize = if small then 14 else 16
		for i, indicator in layers do
			indicator.Position = xy((if small then 141 else 179) + 9 * i, if small then 26 else 61)
		end
		bar.Position = xy(17, if small then 34 else 69)
		back.Size = xy(if size.Y < 490 then 108 else 160, 41)
		back.Text = if size.Y < 490 then "戻る" else "Backspace    戻る"
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)
	local inset = GuiService:GetPropertyChangedSignal("TopbarInset"):Connect(resize)
	gui.Destroying:Once(function()
		inset:Disconnect()
	end)
	resize()

	local function identify(avatar: string, owner: number)
		for side, role in roles do
			local name = owners[controllers[role]]
			if side == owner then
				name = if avatar == "Loading" then "読込中" elseif avatar == "StandIn" then "仮人形" else "本人"
			end
			players[side].Text = "P" .. side .. "   " .. names[side] .. "      " .. (name or "ゲスト")
			feedback[side].Text = hint(side)
		end
	end
	local function ready(side: number)
		prompt.Text = "P" .. side .. "     [ " .. strike .. " ]  でスタート"
		notice.Visible = false
		guide.Visible = true
		resize()
		return function()
			guide.Visible = false
			resize()
		end
	end
	local function noticeText(text: string, color: string)
		notice.Visible = text ~= ""
		call.Text = text
		call.TextColor3 = Color3.fromHex(color)
	end
	local function response(side: number, hand: Feedback.Hand, t: number)
		local readout = feedback[side]
		local age = t - hand.changedAt
		verdicts[side](hand, age)
		if age < 0.42 then
			local prefix = events[hand.event] or ""
			readout.Text = if hand.event == "broken" then "保持が途切れた" else prefix .. hand.grade
			readout.TextColor3 = grades[hand.grade]
		else
			local nextMarker = hand.nextMarker
			readout.Text = if hand.hold
				then "保持中"
				elseif nextMarker and nextMarker.glyph == "Button" then "丸印    " .. strike .. " のみ"
				else hint(side)
			readout.TextColor3 = Color3.fromHex(colors[side])
		end
	end
	local approaches: { [string]: string } = {
		Climb = "上り",
		Drop = "急降下",
		Junction = "水平へ",
		Pounce = "飛びかかり",
		Escape = "脱出",
		["Tea cups"] = "減速",
		Return = "加速",
	}
	local function draw(t: number, state: Feedback.State)
		for side, hand in state.hands do
			response(side, hand, t)
		end
		local progress = math.clamp(t / clock.duration, 0, 1)
		local beat = clock.at(t)
		local section = clock.section(t)
		local measure = math.clamp(math.floor(beat / 4) + 1, 1, measures)
		if section.title then
			title.Text = section.title
			title.TextSize = if section.song == "cupboard" then 20 else 24
		end
		info.Text = string.format(
			if title.Visible then layout.mode .. "  /  %g BPM   %s" else "%g BPM  %s",
			60 / section.period,
			section.key
		)
		for i, indicator in layers do
			indicator.BackgroundTransparency = if stats.layers >= i then 0 else 0.77
		end
		local upcoming, left = course.warning(t)
		local destination = routeHint(clock, t)
		if destination then
			bar.Text = destination
			bar.TextColor3 = Color3.fromHex(gold)
		elseif upcoming and left then
			bar.Text = string.format("%s   あと %d 拍", approaches[upcoming] or "変速", math.ceil(left))
			bar.TextColor3 = Color3.fromHex(gold)
		else
			bar.Text = if t < 0 then "予備拍   /   8" else string.format("BAR   %02d   /   %02d", measure, measures)
			bar.TextColor3 = Color3.fromHex(ivory)
		end
		score.Text = string.format("%07d", stats.points)
		totals.Text = string.format("LINK  %d     BURST  %d", stats.links, stats.burst)
		meters[1].Size = UDim2.fromScale(stats.gauge / 100, 1)
		meters[2].Size = UDim2.fromScale(progress, 1)
		captions[1].Text = if stats.gauge >= 100
			then "共鳴     BURST READY"
			else "共鳴     " .. stats.gauge .. " / 100"
		captions[2].Text = string.format("ゴールまで    %.1f 秒", math.max(0, clock.duration - math.max(0, t)))
		if t < -R.countIn then
			noticeText("READY", gold)
		elseif t < 0 then
			noticeText("カウント     " .. math.ceil(-beat), gold)
		elseif
			t - state.team.at < 0.72
			and (
				state.team.kind == "burst"
				or state.team.kind == "sync"
				or math.floor(beat / 4) == math.floor(clock.at(state.team.at) / 4)
			)
		then
			noticeText(awarded[state.team.kind], if state.team.kind == "burst" then gold else violet)
		elseif t - state.team.failedAt < 0.72 then
			noticeText(failures[state.team.failure], "ffacb4")
		else
			notice.Visible = false
		end
	end
	local function finish(data: any)
		notice.Visible = false
		track.Visible, board.Visible = false, false
		for _, card in seats do
			card.Visible = false
		end
		result.Visible = true
		center(result, layout.mode .. "     /     FINISH", 15, 674, 22, gold)
		center(result, string.format("%d   /   %d  pts", data.score, data.maxScore), 48, 674, 39, ivory)
		center(
			result,
			string.format(
				"協力   %d       バースト   %d       同期   %d / %d",
				data.links,
				data.burst,
				data.syncSuccess,
				data.syncGroups
			),
			104,
			674,
			20,
			violet
		)
		local columns = { "Accuracy", "Perfect", "Great", "Good", "Miss" }
		local rows = { 169, 205 }
		for column, field in columns do
			local titleText = if field == "Accuracy" then "HIT" else string.upper(field)
			local x = 123 + (column - 1) * 105
			local header = center(result, titleText, 141, 105, 16, ivory)
			header.Position = xy(x, 141)
			header.TextColor3 = grades[titleText] or Color3.fromHex(ivory)
			for side, role in roles do
				local y = rows[side]
				local count = data[role .. field]
				local value = if field == "Accuracy" then string.format("%.1f%%", count * 100) else tostring(count)
				local cell = center(result, value, y, 105, 21, ivory)
				cell.Position = xy(x, y)
			end
		end
		for side, name in names do
			label(result, "P" .. side .. "   " .. name, v(33, rows[side]), 100, 20, colors[side])
		end
		center(
			result,
			string.format(
				"同期失敗     未入力  %d     精度  %d     打点差  %d",
				data.syncMissing,
				data.syncGradeMiss,
				data.syncSpreadMiss
			),
			256,
			674,
			19,
			gold
		)
		center(
			result,
			string.format(
				"音の予約   %d     失敗  %d     繰り越し  %d",
				data.audioScheduled,
				data.dropped,
				data.audioDeferred
			),
			302,
			674,
			17,
			ivory
		)
		center(result, "Backspace   で戻る", 345, 674, 16, gold)
	end
	return { identify = identify, ready = ready, draw = draw, finish = finish, notice = noticeText }
end
