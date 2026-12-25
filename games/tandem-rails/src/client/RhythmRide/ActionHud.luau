--!strict
local ui = require(script.Parent.Panels)
local Action = require(game:GetService("ReplicatedStorage").Shared.RhythmActionRound)
local v = Vector2.new
local ivory, amber, mint = ui.ivory, "ffd877", "8cffe3"
local function centered(parent: Instance, text: string, y: number, width: number, size: number, color: string)
	local label = ui.label(parent, text, v(0, y), width, size, color)
	label.TextXAlignment = Enum.TextXAlignment.Center
	return label
end
local function strip(parent: Instance, x: number, y: number, w: number, h: number, color: string)
	local frame = Instance.new("Frame")
	frame.Position = UDim2.fromOffset(x, y)
	frame.Size = UDim2.fromOffset(w, h)
	frame.BorderSizePixel = 0
	frame.BackgroundColor3 = Color3.fromHex(color)
	frame.Parent = parent
	ui.round(frame, h / 2)
	return frame
end

return function(
	gui: ScreenGui,
	round: Action.Round,
	controllers: { [string]: string },
	key: string,
	dispatch: (string) -> (),
	firstSide: number?
)
	local split, clock = round.split, round.clock
	local name = if split then "シーソーリレー" else "ふたりの大跳躍"
	local panel, scaleCards = ui.cards(gui)
	local title = panel("Course", 0, 0, 254, 83)
	ui.label(title, round.mode .. "   " .. name, v(16, 8), 229, 20, ivory)
	local song = ui.label(title, clock.section(0).title or name, v(17, 39), 222, 14, amber)
	strip(title, 16, 67, 222, 5, "685765")
	local progress = strip(title, 16, 67, 1, 5, mint)
	local board = panel("Collection", 1, 0, 188, 83)
	board.Visible = false
	local count = ui.label(board, "", v(16, 6), 164, 25, amber)
	local clear = ui.label(board, "", v(17, 43), 163, 16, ivory)
	local stop = panel("Back", 1, 1, 170, 43)
	local button = Instance.new("TextButton")
	button.Size = UDim2.fromScale(1, 1)
	button.BackgroundTransparency = 1
	button.TextColor3, button.Font, button.TextSize = Color3.fromHex(ivory), Enum.Font.GothamBold, 15
	button.Text = "Backspace    戻る"
	button.Activated:Connect(function()
		dispatch("StopRhythm")
	end)
	button.Parent = stop

	local twoPlayers = controllers.Front == "human" and controllers.Rear == "human"
	local function who(role: string)
		local controller = controllers[role]
		if twoPlayers then
			return if (role == "Front") == (firstSide ~= 2) then "パッド 1" else "パッド 2"
		end
		return if controller == "cpu"
			then "CPU"
			elseif controller == "human" then "プレイヤー"
			elseif controller == "recorded" then "再生"
			else "AI"
	end
	local front = if split then "赤" else "ハンドル"
	local rear = if split then "青" else "ジャンプ"
	local roles = panel("Pair", 0, 1, 231, 70)
	ui.label(roles, front .. "    " .. who("Front"), v(16, 6), 212, 17, if split then "ff969f" else "ffc478")
	ui.label(roles, rear .. "    " .. who("Rear"), v(16, 33), 212, 17, if split then "90cbff" else "7feeff")

	local card = panel("Instructions", 0.5, 0.5, 626, 312)
	card.BackgroundTransparency = 0.06
	centered(card, name, 16, 626, 29, ivory)
	local sub = centered(card, "準備中…", 58, 626, 19, amber)
	strip(card, 34, 96, 558, 2, "725764")
	local line1 = centered(card, "", 115, 626, 21, ivory)
	local line2 = centered(card, "", 155, 626, 21, ivory)
	local line3 = centered(card, "", 195, 626, 20, mint)
	local start = centered(card, "", 252, 626, 21, amber)
	local hint = panel("Coach", 0.5, 0, 427, 49)
	local prompt = centered(hint, "", 9, 427, 21, ivory)
	hint.Visible = false
	local function resize()
		local size = gui.AbsoluteSize
		local scale = math.min(size.X / 1190, size.Y / 736)
		scaleCards(math.clamp(scale, 0.43, 1.26))
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)
	resize()
	local function ready(side: number)
		card.Visible = true
		sub.Text = if twoPlayers
			then "パッド 1    " .. (if side == 1 then front else rear) .. "      パッド 2    " .. (if side
					== 1
				then rear
				else front)
			else "あなたの担当   " .. (if side == 1 then front else rear)
		local press = if twoPlayers then key else key .. " / Space"
		if split then
			line1.Text = press .. " で跳ぶ。空中でもう一度押すと急降下"
			line2.Text = "自分の色のシーソーで踏み込み、相棒を飛ばす"
			line3.Text = "飛ばされたらそのまま。届かなければ自力で跳ぶ"
		else
			line1.Text = "ハンドル　左右で進路を選ぶ。空中は直進"
			line2.Text = "ジャンプ　" .. press .. " を離すと小跳び。バネでは長押し"
			line3.Text = "バネの正面にチーズ。小跳びなら着地後に門へ"
		end
		start.Text = (if twoPlayers then "パッド 1 の  " else "") .. "[ " .. press .. " ]    で出発"
		return function()
			card.Visible = false
		end
	end
	local function draw(t: number, beat: number)
		card.Visible = false
		board.Visible = true
		local stats = round.stats
		local section = clock.section(t)
		song.Text = section.title or name
		progress.Size = UDim2.fromOffset(1 + 221 * math.clamp(t / clock.duration, 0, 1), 5)
		count.Text = string.format("チーズ   %02d", stats.cheese)
		clear.Text = string.format("突破  %d    接触  %d", stats.cleared, stats.collisions)
		local message = ""
		if beat < 0 then
			message = if beat < -8 then "まもなく出発" else "出発まで    " .. math.ceil(-beat)
		elseif beat < 3 then
			message = if split then "糸巻きを跳び越えよう" else "木箱のない線路へ"
		elseif not split and beat > 8 and beat < 11 then
			message = "糸巻きは短く跳び越えよう"
		elseif beat > 11 and beat < 15.2 then
			message = if split
				then "色のついた台で相棒を飛ばそう"
				else "金色のバネに合わせて溜めよう"
		elseif beat > 16 and beat < 18.75 and not split then
			message = if round.cars[1].height > 5
				then "大ジャンプ！ そのままチーズへ"
				else "着地したら青緑の門へ"
		elseif not split and beat > 23 and beat < 25.8 and round.cars[1].height > 5 then
			message = "ジャンプ係は空中で押し直して着地"
		else
			local destination, left = clock.upcoming(t)
			if destination then
				message = (
					if destination == "boss"
						then "黒ひげの大追跡"
						elseif destination == "cupboard" then "食器棚"
						else "本線へ"
				)
					.. "    あと "
					.. tostring(left)
					.. " 拍"
			end
		end
		hint.Visible = message ~= ""
		prompt.Text = message
	end
	local function finish(result: any)
		hint.Visible = false
		card.Visible = true
		sub.Text = "ゴール！    " .. result.score .. " 点"
		line1.Text = string.format(
			"チーズ %d 個     突破 %d 回     接触 %d 回",
			result.cheese,
			result.passed,
			result.bumps
		)
		line2.Text = if split
			then string.format("相棒を飛ばした回数    %d", result.launched)
			else string.format(
				"大ジャンプ %d 回    くぐり抜け %d 回",
				result.launched,
				result.underpasses
			)
		line3.Text = if split
			then string.format("自力で切り抜けた回数    %d", result.lowSaves)
			else string.format("やわらかく着地した回数    %d", result.softLandings)
		start.Text = "Backspace    コース選択へ"
	end
	return { ready = ready, draw = draw, finish = finish }
end
