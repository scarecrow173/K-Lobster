--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CoreUtils = require(ReplicatedStorage.CoreUtils)
local Config = require(ReplicatedStorage.Shared.Config)

ReplicatedStorage:SetAttribute("SandboxProgress", CoreUtils.progress(Config.completedSteps, Config.totalSteps))

require(script.Parent.Parent:WaitForChild("GameServerRuntime")).start(script, "sandbox")
