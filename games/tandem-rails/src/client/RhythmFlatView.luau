--!strict
-- The flat chart owns the entire play surface. Trial timing, audio and input stay with RhythmTrial.
local storage = game:GetService("ReplicatedStorage")
local R = require(storage.Shared.Rhythm)
local routeHint = require(script.Parent.RhythmRouteHint)
local grades = require(script.Parent.RhythmGrades)
local Chart = require(storage.Shared.RhythmChart)
type Round = typeof(Chart.run("G-2", R))
local roles = { "Front", "Rear" }

return function(
	gui: ScreenGui,
	mode: string,
	controllers: { [string]: string },
	round: Round,
	strike: string,
	waiting: boolean
)
	local function label(x: number, y: number, w: number, h: number, txt: string, color: Color3)
		local v = Instance.new("TextLabel")
		v.AnchorPoint = Vector2.new(0.5, 0.5)
		v.Position = UDim2.fromScale(x, y)
		v.Size = UDim2.fromScale(w, h)
		v.BackgroundColor3 = Color3.fromRGB(12, 19, 35)
		v.BorderSizePixel = 0
		v.TextColor3 = color
		v.TextScaled = true
		v.Font = Enum.Font.Code
		v.Text = txt
		v.Parent = gui
		return v
	end
	local clock = round.clock
	local measures = clock.beats / 4
	local function tempo(t: number)
		local section = clock.section(t)
		local layers = if clock.track then "  MIX " .. round.stats.layers .. "/3" else ""
		return string.format("%g BPM %s%s", 60 / section.period, section.key, layers)
	end
	local white = Color3.new(1, 1, 1)
	local colors = { Color3.fromRGB(72, 231, 221), Color3.fromRGB(255, 173, 84) }
	label(0.5, 0.5, 1, 1, "", white)
	local status = label(0.5, 0.09, 0.91, 0.06, mode .. " / LOADING", white)
	local feedback = {}
	for i = 1, 2 do
		feedback[i] = label(0.5, 0.16 + i * 0.29, 0.6, 0.044, "P" .. i, colors[i])
	end
	local controls = if mode == "G-2"
		then "L/R = D-pad    " .. strike .. " = HIT    + HOLD    < > SWITCH    ^ RELEASE"
		else strike .. " = HIT     |     Play your lane and answer your partner"
	label(0.5, 0.88, 0.9, 0.045, controls, white)
	local function footer(t: number)
		return string.format(
			"P1 %s   /   P2 %s      GOLD = LINK      %s      Backspace = EXIT",
			controllers.Front,
			controllers.Rear,
			routeHint(clock, t) or clock.section(t).title or "PRACTICE"
		)
	end
	local caption = label(0.5, 0.94, 0.9, 0.034, footer(0), white)
	local icons: { [string]: string } = { x = strike, L = "L", R = "R", l = "L+", r = "R+", d = strike .. "+", u = "^" }
	local views = {}
	local tails = {}
	for i, n in round.notes do
		if n.finish then
			local tail = label(0, 0.07 + n.side * 0.29, (n.finish - n.slot) * R.beat / 2 * R.scroll, 0.009, "", white)
			tail.BackgroundColor3 = colors[n.side]
			tail.Visible = false
			tail.ZIndex = 1
			tails[i] = tail
		end
		local v = label(0, 0.07 + n.side * 0.29, 0.046, 0.07, icons[n.key] or n.key, colors[n.side])
		v.ZIndex = 2
		v.Visible = false
		if n.link then
			v.BackgroundColor3 = Color3.fromRGB(97, 71, 21)
		end
		views[i] = v
	end
	local line = label(R.line, 0.5, 0.003, 0.47, "", white)
	line.BackgroundColor3 = white
	line.Visible = not waiting
	local function ready(side: number)
		local prompt =
			label(0.5, 0.445, 0.85, 0.086, "[ " .. strike .. " ]  準備できたらスタート", colors[side])
		local hint = label(0.5, 0.56, 0.85, 0.043, "8拍のカウント後、白い線に合わせて演奏", white)
		status.Text = mode .. "     /     " .. tempo(0) .. "     /     " .. measures .. " BARS"
		local upper = feedback[1].Position
		feedback[1].Position = UDim2.fromScale(0.5, 0.26)
		for i, role in roles do
			local who = if i == side then "YOU" elseif controllers[role] == "agent" then "AI" else controllers[role]
			feedback[i].Text = (if i == 1 then "上段    P1    " else "下段    P2    ") .. who
		end
		return function()
			prompt:Destroy()
			hint:Destroy()
			feedback[1].Position = upper
			line.Visible = true
		end
	end
	local function miss(side: number)
		feedback[side].Text = "P" .. side .. "  MISS"
		feedback[side].TextColor3 = grades.MISS
	end
	local function hit(side: number, note: Chart.Note, link: string?)
		feedback[side].TextColor3 = grades[note.result :: string]
		local ms = math.round(note.delta or 0)
		local offset = if ms == 0 then "0" else string.format("%+d", ms)
		feedback[side].Text = string.format("P%d  %s  %s ms  %s", side, note.result or "", offset, link or "")
	end
	local function draw(t: number, visual: number, dropped: number)
		local visualBeat = clock.at(visual)
		for i, n in round.notes do
			local x = clock.positionAtBeat(n.slot, visualBeat)
			local tail = tails[i]
			if tail and n.finish then
				local stop = clock.positionAtBeat(n.finish, visualBeat)
				local start = math.max(R.line, x)
				tail.Visible = start < 1 and stop > start and n.result ~= "MISS"
				if tail.Visible then
					tail.Position = UDim2.fromScale((start + stop) / 2, 0.07 + n.side * 0.29)
					tail.Size = UDim2.fromScale(stop - start, 0.009)
				end
			end
			local v = views[i]
			v.Visible = R.visible(x) and (not n.result or n.result == "MISS")
			if v.Visible then
				v.Position = UDim2.fromScale(x, 0.07 + n.side * 0.29)
				if n.result == "MISS" then
					v.TextColor3 = Color3.fromRGB(255, 70, 70)
				end
			end
		end
		caption.Text = footer(t)
		status.Text = string.format(
			"%s    %s    BAR %02d / %02d    %d pts    LINK %d    ENERGY %d    DROP %d",
			mode,
			tempo(t),
			math.clamp(math.floor(round.clock.at(t) / 4) + 1, 0, measures),
			measures,
			round.stats.points,
			round.stats.links,
			round.stats.gauge,
			dropped
		)
	end
	local function finish(result: any)
		status.Text = string.format(
			"%s   %d / %d pts   LINK %d   BURST %d   DROP %d",
			mode,
			result.score,
			result.maxScore,
			result.links,
			result.burst,
			result.dropped
		)
		for i, role in roles do
			feedback[i].TextColor3 = colors[i]
			feedback[i].Text = string.format(
				"P%d   PERFECT %d   GREAT %d   GOOD %d   MISS %d   HIT %.1f%%",
				i,
				result[role .. "Perfect"],
				result[role .. "Great"],
				result[role .. "Good"],
				result[role .. "Miss"],
				result[role .. "Accuracy"] * 100
			)
		end
	end
	return { ready = ready, hit = hit, miss = miss, draw = draw, finish = finish }
end
