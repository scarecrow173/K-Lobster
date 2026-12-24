--!strict
local GuiService = game:GetService("GuiService")
local shared = game:GetService("ReplicatedStorage").Shared
local R = require(shared.Rhythm)
local Feedback = require(shared.G2Feedback)
local ui = require(script.Parent.Panels)
local label, round, ivory = ui.label, ui.round, ui.ivory
local v, xy = Vector2.new, UDim2.fromOffset
local orange, cyan, gold, violet = "ffb558", "72eeff", "ffdb94", "eab4ff"
local colors = { orange, cyan }
local roles, names = { "Front", "Rear" }, { "方向", "打撃" }
local events: { [string]: string } = { hold = "保持  ", switch = "切替  ", release = "解除  " }
local awarded: { [string]: string } =
	{ relay = "RELAY!", overlap = "重ね技  LINK!", sync = "同期  SYNC!", burst = "BURST!" }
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
	controllers: { [string]: string },
	stats: { points: number, links: number, burst: number, gauge: number },
	strike: string,
	dispatch: (string) -> ()
)
	local panel, scale = ui.cards(gui)
	local track = panel("Track", 0, 0, 228, 103)
	local title = label(track, "Tandem Rails", v(16, 6), 204, 30, ivory)
	title.Font = Enum.Font.FredokaOne
	local info = label(track, string.format("G-2    /    %d BPM", 60 / R.beat), v(17, 44), 201, 16, gold)
	local bar = label(track, "全 56 小節", v(17, 69), 201, 17, ivory)
	local board = panel("Score", 1, 0, 215, 90)
	local score = center(board, "0000000", 1, 215, 42, ivory)
	score.Font = Enum.Font.GothamBlack
	local totals = center(board, "LINK  0     BURST  0", 54, 215, 17, violet)

	local seats, feedback, players, meters, captions = {}, {}, {}, {}, {}
	for side = 1, 2 do
		local card = panel(roles[side], side - 1, 1, 236, 108)
		seats[side] = card
		local who = label(card, "", v(16, 5), 208, 18, colors[side])
		players[side] = who
		feedback[side] = label(card, "", v(16, 30), 207, 21, ivory)
		captions[side] = label(
			card,
			if side == 1 then "共鳴     0 / 100" else "ゴールまで    " .. R.duration .. " 秒",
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
	legend(97, "P1   ←   →", "外側の矢印    十字キーの左右 ＋ " .. strike, orange)
	legend(136, "P2     ◇", "中央のひし形    " .. strike .. " を押す", cyan)
	legend(175, "長い帯", "押し続ける。二重矢印は方向だけ切替", gold)
	legend(214, "切れ目", "離す。輪付きの矢印は押し直す", gold)
	legend(253, "紫の鎖", "相棒とそろえる。丸印は方向なしで " .. strike, violet)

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
			feedback[side].Text = if side == 1 then "左右  ＋  " .. strike else "中央    " .. strike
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
		if age < 0.42 then
			local prefix = events[hand.event] or ""
			readout.Text = if hand.event == "broken" then "保持が途切れた" else prefix .. hand.grade
			readout.TextColor3 = Color3.fromHex(if hand.grade == "MISS" then "ff94a4" else ivory)
		else
			local nextMarker = hand.nextMarker
			readout.Text = if hand.hold
				then "保持中"
				elseif nextMarker and nextMarker.glyph == "Button" then "丸印    " .. strike .. " のみ"
				elseif side == 1 then "左右  ＋  " .. strike
				else "中央    " .. strike
			readout.TextColor3 = Color3.fromHex(colors[side])
		end
	end
	local function draw(t: number, state: Feedback.State)
		for side, hand in state.hands do
			response(side, hand, t)
		end
		local progress = math.clamp(t / R.duration, 0, 1)
		local measure = math.clamp(math.floor(t / R.bar) + 1, 1, 56)
		bar.Text = if t < 0 then "予備拍   /   8" else string.format("BAR   %02d   /   56", measure)
		score.Text = string.format("%07d", stats.points)
		totals.Text = string.format("LINK  %d     BURST  %d", stats.links, stats.burst)
		meters[1].Size = UDim2.fromScale(stats.gauge / 100, 1)
		meters[2].Size = UDim2.fromScale(progress, 1)
		captions[1].Text = if stats.gauge >= 100
			then "共鳴     BURST READY"
			else "共鳴     " .. stats.gauge .. " / 100"
		captions[2].Text = string.format("ゴールまで    %.1f 秒", math.max(0, R.duration - math.max(0, t)))
		if t < -R.countIn then
			noticeText("READY", gold)
		elseif t < 0 then
			noticeText("カウント     " .. math.ceil(-t / R.beat), gold)
		elseif
			t - state.team.at < 0.72
			and (
				state.team.kind == "burst"
				or state.team.kind == "sync"
				or math.floor(t / R.bar) == math.floor(state.team.at / R.bar)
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
		center(result, "G-2     /     FINISH", 15, 674, 22, gold)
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
		for side, role in roles do
			local y = 154 + (side - 1) * 48
			label(result, "P" .. side .. "   " .. names[side], v(38, y), 115, 20, colors[side])
			label(
				result,
				string.format(
					"HIT  %.1f%%      PERFECT  %d      MISS  %d",
					data[role .. "Accuracy"] * 100,
					data[role .. "Perfect"],
					data[role .. "Miss"]
				),
				v(170, y),
				478,
				20,
				ivory
			)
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
