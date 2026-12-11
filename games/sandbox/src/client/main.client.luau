--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CoreUtils = require(ReplicatedStorage.CoreUtils)
local Config = require(ReplicatedStorage.Shared.Config)

local progress = CoreUtils.progress(Config.completedSteps, Config.totalSteps)
print(`Sandbox ready ({progress * 100}%)`)
