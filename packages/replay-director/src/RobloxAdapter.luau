--!strict

local ReplayDirectorTypes = require(script.Parent)

type Vector = ReplayDirectorTypes.Vector
type PoseMap = ReplayDirectorTypes.PoseMap
type CameraSample = ReplayDirectorTypes.CameraSample
type ReplayEvent = ReplayDirectorTypes.ReplayEvent
type Binding = { id: string, instance: PVInstance }
type Bindings = { Binding }
type EventsCallback = ({ ReplayEvent }) -> ()
type ErrorCallback = (unknown) -> ()
type CaptureCallback = (Enum.VideoCaptureResult, VideoCapture?) -> ()
type AdapterOptions = {
	onError: ErrorCallback?,
	onEvents: EventsCallback?,
}

local RobloxAdapter = {}
RobloxAdapter.__index = RobloxAdapter

local function vectorFromTable(value: Vector): Vector3
	return Vector3.new(value.x, value.y, value.z)
end

function RobloxAdapter.new(options: AdapterOptions?)
	local settings = options or {}
	local hudEnabled: { [LayerCollector]: boolean } = {}
	local hudVisible: { [GuiObject]: boolean } = {}
	local coreGuiEnabled: { [Enum.CoreGuiType]: boolean } = {}
	return setmetatable({
		_onError = settings.onError,
		_onEvents = settings.onEvents,
		_connection = nil,
		_playback = nil,
		_cameraRig = nil,
		_bindings = nil,
		_lastEvents = {},
		_cameraBackup = nil,
		_hudEnabled = hudEnabled,
		_hudVisible = hudVisible,
		_coreGuiEnabled = coreGuiEnabled,
		_captureToken = 0,
		_captureSessionToken = nil,
	}, RobloxAdapter)
end

function RobloxAdapter:_validateBindings(bindings: Bindings)
	if type(bindings) ~= "table" then
		error("bindings must be an ordered array of { id, instance }", 3)
	end
	for index, binding in bindings do
		if type(binding) ~= "table" or type(binding.id) ~= "string" or #binding.id == 0 then
			error(`bindings[{index}] must contain a nonempty string id`, 3)
		end
		if typeof(binding.instance) ~= "Instance" or not binding.instance:IsA("PVInstance") then
			error(`bindings[{index}].instance must be a PVInstance`, 3)
		end
	end
end

function RobloxAdapter:readPivots(bindings: Bindings): PoseMap
	self:_validateBindings(bindings)
	local poses = {}
	for _, binding in bindings do
		local pivot = binding.instance:GetPivot()
		local rotationX, rotationY, rotationZ = pivot:ToEulerAnglesXYZ()
		poses[binding.id] = {
			position = { x = pivot.Position.X, y = pivot.Position.Y, z = pivot.Position.Z },
			rotation = { x = rotationX, y = rotationY, z = rotationZ },
		}
	end
	return poses
end

function RobloxAdapter:applyPivots(poses: PoseMap, bindings: Bindings)
	self:_validateBindings(bindings)
	if type(poses) ~= "table" then
		error("poses must be a table keyed by entity id", 2)
	end
	for _, binding in bindings do
		local pose = poses[binding.id]
		if pose then
			local orientation = CFrame.fromEulerAnglesXYZ(pose.rotation.x, pose.rotation.y, pose.rotation.z)
			binding.instance:PivotTo(CFrame.new(vectorFromTable(pose.position)) * orientation)
		end
	end
end

function RobloxAdapter:hideHud(roots: { Instance })
	if type(roots) ~= "table" then
		error("hud roots must be an array of LayerCollectors or GuiObjects", 2)
	end
	for index, root in roots do
		if typeof(root) ~= "Instance" then
			error(`hud root {index} must be an Instance`, 2)
		end
		if root:IsA("LayerCollector") then
			if self._hudEnabled[root] == nil then
				self._hudEnabled[root] = root.Enabled
			end
			root.Enabled = false
		elseif root:IsA("GuiObject") then
			if self._hudVisible[root] == nil then
				self._hudVisible[root] = root.Visible
			end
			root.Visible = false
		else
			error(`hud root {index} must be a LayerCollector or GuiObject`, 2)
		end
	end
end

function RobloxAdapter:restoreHud()
	for instance, enabled in self._hudEnabled do
		self._hudEnabled[instance] = nil
		pcall(function()
			instance.Enabled = enabled
		end)
	end
	for instance, visible in self._hudVisible do
		self._hudVisible[instance] = nil
		pcall(function()
			instance.Visible = visible
		end)
	end
end

function RobloxAdapter:hideCoreGui()
	local starterGui = game:GetService("StarterGui")
	for _, coreType in Enum.CoreGuiType:GetEnumItems() do
		if coreType ~= Enum.CoreGuiType.All then
			local ok, enabled = pcall(function()
				return starterGui:GetCoreGuiEnabled(coreType)
			end)
			if ok and self._coreGuiEnabled[coreType] == nil then
				self._coreGuiEnabled[coreType] = enabled
			end
		end
	end
	starterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, false)
end

function RobloxAdapter:restoreCoreGui()
	local starterGui = game:GetService("StarterGui")
	for coreType, enabled in self._coreGuiEnabled do
		self._coreGuiEnabled[coreType] = nil
		pcall(function()
			starterGui:SetCoreGuiEnabled(coreType, enabled)
		end)
	end
end

function RobloxAdapter:_currentCamera(): Camera
	local camera = workspace.CurrentCamera
	if camera == nil then
		error("workspace.CurrentCamera is not available", 3)
	end
	return camera
end

function RobloxAdapter:attachCamera()
	local camera = self:_currentCamera()
	if self._cameraBackup == nil then
		self._cameraBackup = {
			camera = camera,
			cameraType = camera.CameraType,
			cframe = camera.CFrame,
			focus = camera.Focus,
			fieldOfView = camera.FieldOfView,
		}
	end
	camera.CameraType = Enum.CameraType.Scriptable
end

function RobloxAdapter:restoreCamera()
	local backup = self._cameraBackup
	if backup == nil then
		return
	end
	self._cameraBackup = nil
	pcall(function()
		backup.camera.CameraType = backup.cameraType
		backup.camera.CFrame = backup.cframe
		backup.camera.Focus = backup.focus
		backup.camera.FieldOfView = backup.fieldOfView
	end)
end

function RobloxAdapter:applyCamera(sample: CameraSample)
	local camera = self:_currentCamera()
	local position = vectorFromTable(sample.position)
	local target = vectorFromTable(sample.target)
	if (target - position).Magnitude < 1e-5 then
		local fallback = camera.CFrame.LookVector
		if fallback.Magnitude < 1e-5 then
			fallback = Vector3.new(0, 0, -1)
		end
		target = position + fallback
	end
	camera.CFrame = CFrame.lookAt(position, target)
	camera.Focus = CFrame.new(target)
	camera.FieldOfView = math.clamp(sample.fov, 1, 120)
end

function RobloxAdapter:_stepPlayback(dt: number)
	local ok, reason = xpcall(function()
		local playback = self._playback
		if playback == nil then
			return
		end
		local poses, events = playback:update(dt)
		self._lastEvents = events
		if self._bindings ~= nil then
			self:applyPivots(poses, self._bindings)
		end
		if self._cameraRig ~= nil then
			self:applyCamera(self._cameraRig:sample(playback:getTime()))
		end
		if self._onEvents ~= nil and #events > 0 then
			self._onEvents(events)
		end
		if self._playback == playback and playback:getTime() >= playback:getDuration() then
			self:stop()
		end
	end, debug.traceback)
	if not ok then
		self:_handleRuntimeError(reason)
	end
end

function RobloxAdapter:_handleRuntimeError(reason: unknown)
	self:stop()
	if self._onError then
		self._onError(reason)
	else
		warn(reason)
	end
end

function RobloxAdapter:startPlayback(playback: any, cameraRig: any?, bindings: Bindings?)
	if type(playback) ~= "table" or type(playback.update) ~= "function" or type(playback.sample) ~= "function" then
		error("playback must be a replay-director Playback", 2)
	end
	if cameraRig ~= nil and (type(cameraRig) ~= "table" or type(cameraRig.sample) ~= "function") then
		error("cameraRig must be a replay-director CameraRig", 2)
	end
	if bindings ~= nil then
		self:_validateBindings(bindings)
	end

	self:stopPlayback()
	self._playback = playback
	self._cameraRig = cameraRig
	self._bindings = bindings
	self._lastEvents = {}
	if cameraRig ~= nil then
		self:attachCamera()
		self:applyCamera(cameraRig:sample(playback:getTime()))
	end

	local runService = game:GetService("RunService")
	self._connection = runService.RenderStepped:Connect(function(deltaTime: number)
		self:_stepPlayback(deltaTime)
	end)
end

function RobloxAdapter:stopPlayback()
	if self._connection ~= nil then
		self._connection:Disconnect()
		self._connection = nil
	end
	self._playback = nil
	self._cameraRig = nil
	self._bindings = nil
	self:restoreCamera()
end

function RobloxAdapter:pause()
	if self._playback ~= nil then
		self._playback:pause()
	end
end

function RobloxAdapter:resume()
	if self._playback ~= nil then
		self._playback:resume()
	end
end

function RobloxAdapter:seek(time: number, emitEvents: boolean?)
	if self._playback ~= nil then
		return self._playback:seek(time, emitEvents)
	end
	return 0, {}
end

function RobloxAdapter:getLastEvents(): { ReplayEvent }
	return table.clone(self._lastEvents)
end

function RobloxAdapter:startVideoCapture(onResult: CaptureCallback, hudRoots: { Instance }?): (boolean, unknown)
	if type(onResult) ~= "function" then
		error("onResult must be a function", 2)
	end
	if self._captureSessionToken ~= nil then
		return false, "video capture is already active"
	end

	self._captureToken += 1
	local token = self._captureToken
	self._captureSessionToken = token

	local ok, startedOrError, status = pcall(function()
		if hudRoots ~= nil then
			self:hideHud(hudRoots)
		end
		local captureService = game:GetService("CaptureService")
		if captureService == nil or type(captureService.StartVideoCaptureAsync) ~= "function" then
			return false, "CaptureService video capture is not supported in this environment"
		end
		local startStatus = captureService:StartVideoCaptureAsync(function(result, video)
			if self._captureSessionToken == token then
				self._captureSessionToken = nil
				self:restoreHud()
			end
			onResult(result, video)
		end, {})
		return startStatus == Enum.VideoCaptureStartedResult.Success, startStatus
	end)

	if not ok then
		if self._captureSessionToken == token then
			self._captureSessionToken = nil
			self:restoreHud()
		end
		return false, startedOrError
	end
	if not startedOrError then
		if self._captureSessionToken == token then
			self._captureSessionToken = nil
			self:restoreHud()
		end
		return false, status
	end
	return true, nil
end

function RobloxAdapter:stopVideoCapture(): (boolean, unknown)
	if self._captureSessionToken == nil then
		return true, nil
	end
	self._captureSessionToken = nil
	local ok, reason = pcall(function()
		local captureService = game:GetService("CaptureService")
		if captureService == nil or type(captureService.StopVideoCapture) ~= "function" then
			error("CaptureService video capture is not supported in this environment", 0)
		end
		captureService:StopVideoCapture()
	end)
	self:restoreHud()
	return ok, reason
end

function RobloxAdapter:isCaptureActive(): boolean
	return self._captureSessionToken ~= nil
end

function RobloxAdapter:stop()
	self:stopPlayback()
	self:stopVideoCapture()
	self:restoreCoreGui()
	self:restoreHud()
end

return RobloxAdapter
