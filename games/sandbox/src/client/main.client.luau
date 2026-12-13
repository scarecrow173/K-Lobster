--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CoreUtils = require(ReplicatedStorage.CoreUtils)
local Config = require(ReplicatedStorage.Shared.Config)

local progress = CoreUtils.progress(Config.completedSteps, Config.totalSteps)

require(script.Parent.Parent:WaitForChild("GameClientRuntime")).start(script, "sandbox", progress)
