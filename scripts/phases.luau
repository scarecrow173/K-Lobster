--!strict

local fs = require("@lune/fs")
local serde = require("@lune/serde")
local reporter = require("./validators/reporter")

local stages = {
	{
		id = "phase1_greybox",
		criteria = { "playable_loop", "playtest_approval" },
		nextWork = "代表画面を選び、制作規約を検査コードにする",
	},
	{
		id = "phase2_architecture",
		criteria = { "pipeline_validated", "vertical_slice_approval" },
		nextWork = "承認済みの工程で機能と素材を揃える",
	},
	{
		id = "phase3_production",
		criteria = { "feature_complete", "content_complete", "end_to_end_playthrough" },
		nextWork = "追加を凍結し、実機で操作感と負荷を測る",
	},
	{
		id = "phase4_polish",
		criteria = { "ux_approval", "structural_changes_complete" },
		nextWork = "コードを凍結し、不具合を影響度別に仕分ける",
	},
	{
		id = "phase5_qa",
		criteria = { "zero_open_s1_s2", "device_playthrough", "release_candidate_approval" },
		nextWork = "公開判断と監視体制を確認する",
	},
	{
		id = "phase6_liveops",
		criteria = { "release_record", "monitoring_and_rollback", "retention_review" },
		nextWork = "定着率とエラーを追跡する",
	},
}

local function read(path: string, report: reporter.Report)
	local ok, data = pcall(function()
		return serde.decode("toml", fs.readFile(path))
	end)
	if not ok then
		report(
			"PHASE_FILE",
			path,
			tostring(data),
			"valid phase.toml",
			"Create or repair the game manifest using games/sandbox/phase.toml as a starting point."
		)
		return
	end
	local ids = {}
	for _, stage in stages do
		table.insert(ids, stage.id)
	end
	local index = table.find(ids, data.current_phase)
	if not index then
		report(
			"PHASE_ID",
			path,
			tostring(data.current_phase),
			table.concat(ids, ", "),
			"Set current_phase to the reviewed stage ID."
		)
		return
	end
	if data.exit_gate == "approved" then
		local evidence = data.evidence
		for _, key in { "approved_by", table.unpack(stages[index].criteria) } do
			local value = if type(evidence) == "table" then evidence[key] else nil
			if type(value) ~= "string" or not value:find("%S") then
				report(
					"PHASE_EVIDENCE",
					path,
					`Missing evidence.{key}`,
					"Nonblank approval and evidence references",
					`Record {key} under [evidence] after review or keep exit_gate pending.`
				)
			end
		end
	elseif data.exit_gate ~= "pending" or data.evidence ~= "" then
		report(
			"PHASE_GATE",
			path,
			`Invalid exit_gate or evidence ({tostring(data.exit_gate)})`,
			"pending with empty evidence or approved with reviewed evidence",
			'Use exit_gate = "pending" and evidence = "" until review.'
		)
	end
	return index, data
end

return { read = read, stages = stages }
