--!strict

export type Vector = { x: number, y: number, z: number }
export type Pose = { position: Vector, rotation: Vector }
export type PoseMap = { [string]: Pose }
export type RecorderOptions = {
	rate: number,
	capacityFrames: number,
	entityIds: { string },
	maxEvents: number?,
}
export type CameraKey = { time: number, position: Vector, target: Vector, fov: number }
export type CameraSample = { position: Vector, target: Vector, fov: number }
export type ReplayEvent = { frame: number, time: number, tag: string }

local MAGIC = "RDR1"
local VERSION = 1
local HEADER_SIZE = 24
local ANGLE_SCALE = 32767
local TWO_PI = math.pi * 2
local TRANSFORM_SIZE = 18
local FRAME_EPSILON = 1e-6

local function finite(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function expectFinite(value: any, name: string)
	if not finite(value) then
		error(`{name} must be a finite number`, 3)
	end
end

local function expectInteger(value: any, name: string)
	expectFinite(value, name)
	if value % 1 ~= 0 then
		error(`{name} must be an integer`, 3)
	end
end

local function wrapAngle(angle: number): number
	return (angle + math.pi) % TWO_PI - math.pi
end

local function quantizeAngle(angle: number): number
	local scaled = wrapAngle(angle) / math.pi * ANGLE_SCALE
	return math.clamp(math.round(scaled), -32768, 32767)
end

local function dequantizeAngle(value: number): number
	return value / ANGLE_SCALE * math.pi
end

local function interpolateAngle(from: number, to: number, alpha: number): number
	return wrapAngle(from + wrapAngle(to - from) * alpha)
end

local function validateVector(vector: any, name: string)
	if type(vector) ~= "table" then
		error(`{name} must be a vector table`, 3)
	end
	expectFinite(vector.x, `{name}.x`)
	expectFinite(vector.y, `{name}.y`)
	expectFinite(vector.z, `{name}.z`)
end

local function validateTag(tag: any)
	if type(tag) ~= "string" or #tag == 0 then
		error("event tag must be a nonempty string", 3)
	end
	if #tag > 65535 then
		error("event tag must fit in a u16 length", 3)
	end
end

local Recorder = {}
Recorder.__index = Recorder

function Recorder.new(options: RecorderOptions)
	if type(options) ~= "table" then
		error("recorder options must be a table", 2)
	end
	expectFinite(options.rate, "rate")
	if options.rate <= 0 then
		error("rate must be positive", 2)
	end
	expectInteger(options.capacityFrames, "capacityFrames")
	if options.capacityFrames <= 0 then
		error("capacityFrames must be positive", 2)
	end
	if type(options.entityIds) ~= "table" or #options.entityIds == 0 then
		error("entityIds must be a nonempty ordered array", 2)
	end

	local entityIds = table.create(#options.entityIds)
	local entityIndex = {}
	for index, entityId in options.entityIds do
		if type(entityId) ~= "string" or #entityId == 0 then
			error(`entityIds[{index}] must be a nonempty string`, 2)
		end
		if #entityId > 65535 then
			error(`entityIds[{index}] must fit in a u16 length`, 2)
		end
		if entityIndex[entityId] ~= nil then
			error(`duplicate entity id {entityId}`, 2)
		end
		entityIds[index] = entityId
		entityIndex[entityId] = index
	end

	local maxEvents = options.maxEvents or options.capacityFrames * 4
	expectInteger(maxEvents, "maxEvents")
	if maxEvents <= 0 then
		error("maxEvents must be positive", 2)
	end

	local frameStride = 4 + #entityIds * TRANSFORM_SIZE
	return setmetatable({
		_rate = options.rate,
		_capacityFrames = options.capacityFrames,
		_entityIds = entityIds,
		_frameStride = frameStride,
		_ring = buffer.create(options.capacityFrames * frameStride),
		_framesWritten = 0,
		_elapsed = 0,
		_maxEvents = maxEvents,
		_events = {},
		_nextEventOrder = 0,
	}, Recorder)
end

function Recorder:getFrameCount(): number
	return math.min(self._framesWritten, self._capacityFrames)
end

function Recorder:getEntityIds(): { string }
	return table.clone(self._entityIds)
end

function Recorder:recordFrame(poses: PoseMap): number
	if type(poses) ~= "table" then
		error("poses must be a table keyed by entity id", 2)
	end

	local validated = table.create(#self._entityIds)
	for entityPosition, entityId in self._entityIds do
		local pose = poses[entityId]
		if type(pose) ~= "table" then
			error(`missing pose for entity {entityId}`, 2)
		end
		validateVector(pose.position, `poses.{entityId}.position`)
		validateVector(pose.rotation, `poses.{entityId}.rotation`)
		validated[entityPosition] = pose
	end

	local frame = self._framesWritten
	local slot = frame % self._capacityFrames
	local frameOffset = slot * self._frameStride
	buffer.writeu32(self._ring, frameOffset, frame)
	for entityPosition = 1, #self._entityIds do
		local pose = validated[entityPosition]
		local offset = frameOffset + 4 + (entityPosition - 1) * TRANSFORM_SIZE
		buffer.writef32(self._ring, offset, pose.position.x)
		buffer.writef32(self._ring, offset + 4, pose.position.y)
		buffer.writef32(self._ring, offset + 8, pose.position.z)
		buffer.writei16(self._ring, offset + 12, quantizeAngle(pose.rotation.x))
		buffer.writei16(self._ring, offset + 14, quantizeAngle(pose.rotation.y))
		buffer.writei16(self._ring, offset + 16, quantizeAngle(pose.rotation.z))
	end

	self._framesWritten += 1
	return frame
end

function Recorder:advance(dt: number, sample: (number) -> PoseMap): number
	expectFinite(dt, "dt")
	if dt < 0 then
		error("dt must be nonnegative", 2)
	end
	if type(sample) ~= "function" then
		error("sample must be a function", 2)
	end

	self._elapsed += dt
	local targetFrame = math.floor(self._elapsed * self._rate + FRAME_EPSILON)
	local pending = targetFrame - self._framesWritten + 1
	if pending <= 0 then
		return 0
	end

	if pending > self._capacityFrames then
		self._framesWritten = targetFrame - self._capacityFrames + 1
		pending = self._capacityFrames
	end

	local written = 0
	while written < pending do
		self:recordFrame(sample(self._framesWritten / self._rate))
		written += 1
	end
	return written
end

function Recorder:recordEvent(tag: string, frame: number?)
	validateTag(tag)
	local eventFrame = frame
	if eventFrame == nil then
		eventFrame = math.max(self._framesWritten - 1, 0)
	end
	expectInteger(eventFrame, "frame")
	if eventFrame < 0 then
		error("frame must be nonnegative", 2)
	end

	if #self._events >= self._maxEvents then
		table.remove(self._events, 1)
	end

	self._nextEventOrder += 1
	table.insert(self._events, {
		frame = eventFrame,
		tag = tag,
		order = self._nextEventOrder,
	})
end

function Recorder:snapshot(): buffer
	local firstFrame = math.max(0, self._framesWritten - self._capacityFrames)
	local frameCount = self._framesWritten - firstFrame

	local events = {}
	for _, event in self._events do
		if event.frame >= firstFrame and event.frame < self._framesWritten then
			table.insert(events, event)
		end
	end
	table.sort(events, function(left, right)
		if left.frame == right.frame then
			return left.order < right.order
		end
		return left.frame < right.frame
	end)

	local entityBytes = 0
	for _, entityId in self._entityIds do
		entityBytes += 2 + #entityId
	end
	local eventBytes = 0
	for _, event in events do
		eventBytes += 6 + #event.tag
	end

	local totalSize = HEADER_SIZE + entityBytes + frameCount * self._frameStride + eventBytes
	local output = buffer.create(totalSize)
	buffer.writestring(output, 0, MAGIC)
	buffer.writeu8(output, 4, VERSION)
	buffer.writeu8(output, 5, 0)
	buffer.writeu16(output, 6, #self._entityIds)
	buffer.writef32(output, 8, self._rate)
	buffer.writeu32(output, 12, firstFrame)
	buffer.writeu32(output, 16, frameCount)
	buffer.writeu32(output, 20, #events)

	local cursor = HEADER_SIZE
	for _, entityId in self._entityIds do
		buffer.writeu16(output, cursor, #entityId)
		cursor += 2
		buffer.writestring(output, cursor, entityId)
		cursor += #entityId
	end

	for frame = firstFrame, firstFrame + frameCount - 1 do
		local frameOffset = (frame % self._capacityFrames) * self._frameStride
		if buffer.readu32(self._ring, frameOffset) ~= frame then
			error("ring buffer slot does not contain the requested frame", 2)
		end
		buffer.copy(output, cursor, self._ring, frameOffset, self._frameStride)
		cursor += self._frameStride
	end

	for _, event in events do
		buffer.writeu32(output, cursor, event.frame)
		buffer.writeu16(output, cursor + 4, #event.tag)
		cursor += 6
		buffer.writestring(output, cursor, event.tag)
		cursor += #event.tag
	end

	assert(cursor == totalSize, "snapshot size calculation mismatch")
	return output
end

local function requireBytes(length: number, cursor: number, count: number, label: string)
	if count < 0 or cursor < 0 or cursor + count > length then
		error(`invalid replay snapshot: truncated {label}`, 3)
	end
end

local function decodeSnapshot(data: buffer)
	if type(data) ~= "buffer" then
		error("replay snapshot must be a buffer", 2)
	end
	local length = buffer.len(data)
	requireBytes(length, 0, HEADER_SIZE, "header")
	if buffer.readstring(data, 0, 4) ~= MAGIC then
		error("invalid replay snapshot magic", 2)
	end
	if buffer.readu8(data, 4) ~= VERSION then
		error("unsupported replay snapshot version", 2)
	end

	local entityCount = buffer.readu16(data, 6)
	local rate = buffer.readf32(data, 8)
	local firstFrame = buffer.readu32(data, 12)
	local frameCount = buffer.readu32(data, 16)
	local eventCount = buffer.readu32(data, 20)
	if not finite(rate) or rate <= 0 then
		error("invalid replay snapshot rate", 2)
	end

	local cursor = HEADER_SIZE
	local entityIds = table.create(entityCount)
	for index = 1, entityCount do
		requireBytes(length, cursor, 2, "entity id length")
		local idLength = buffer.readu16(data, cursor)
		cursor += 2
		requireBytes(length, cursor, idLength, "entity id")
		entityIds[index] = buffer.readstring(data, cursor, idLength)
		cursor += idLength
	end

	local frameStride = 4 + entityCount * TRANSFORM_SIZE
	local framesOffset = cursor
	requireBytes(length, cursor, frameCount * frameStride, "frames")
	for index = 1, frameCount do
		local expectedFrame = firstFrame + index - 1
		local frameOffset = framesOffset + (index - 1) * frameStride
		if buffer.readu32(data, frameOffset) ~= expectedFrame then
			error("invalid replay snapshot: noncontiguous frame sequence", 2)
		end
	end
	cursor += frameCount * frameStride

	local events = table.create(eventCount)
	for index = 1, eventCount do
		requireBytes(length, cursor, 6, "event header")
		local frame = buffer.readu32(data, cursor)
		local tagLength = buffer.readu16(data, cursor + 4)
		cursor += 6
		requireBytes(length, cursor, tagLength, "event tag")
		local tag = buffer.readstring(data, cursor, tagLength)
		cursor += tagLength
		events[index] = {
			frame = frame,
			time = (frame - firstFrame) / rate,
			tag = tag,
		}
	end

	if cursor ~= length then
		error("invalid replay snapshot: trailing bytes", 2)
	end

	return {
		rate = rate,
		firstFrame = firstFrame,
		frameCount = frameCount,
		frameStride = frameStride,
		framesOffset = framesOffset,
		entityIds = entityIds,
		events = events,
	}
end

local Playback = {}
Playback.__index = Playback

function Playback.new(data: buffer)
	local decoded = decodeSnapshot(data)
	local duration = 0
	if decoded.frameCount > 1 then
		duration = (decoded.frameCount - 1) / decoded.rate
	end

	return setmetatable({
		_data = data,
		_rate = decoded.rate,
		_frameCount = decoded.frameCount,
		_frameStride = decoded.frameStride,
		_framesOffset = decoded.framesOffset,
		_entityIds = decoded.entityIds,
		_events = decoded.events,
		_duration = duration,
		_time = 0,
		_speed = 1,
		_paused = false,
		_eventEmitted = {},
	}, Playback)
end

function Playback:getDuration(): number
	return self._duration
end

function Playback:getTime(): number
	return self._time
end

function Playback:getSpeed(): number
	return self._speed
end

function Playback:setSpeed(speed: number)
	expectFinite(speed, "speed")
	if speed < 0 then
		error("speed must be nonnegative", 2)
	end
	self._speed = speed
end

function Playback:pause()
	self._paused = true
end

function Playback:resume()
	self._paused = false
end

function Playback:play()
	self:resume()
end

function Playback:isPaused(): boolean
	return self._paused
end

function Playback:getEntityIds(): { string }
	return table.clone(self._entityIds)
end

function Playback:getEvents(): { ReplayEvent }
	local events = table.create(#self._events)
	for index, event in self._events do
		events[index] = { frame = event.frame, time = event.time, tag = event.tag }
	end
	return events
end

local function copyVector(x: number, y: number, z: number): Vector
	return { x = x, y = y, z = z }
end

function Playback:sample(time: number): PoseMap
	expectFinite(time, "time")
	local result = {}
	if self._frameCount == 0 then
		return result
	end

	local framePosition = math.clamp(time, 0, self._duration) * self._rate
	local lowerIndex = math.min(math.floor(framePosition), self._frameCount - 1)
	local upperIndex = math.min(lowerIndex + 1, self._frameCount - 1)
	local alpha = math.clamp(framePosition - lowerIndex, 0, 1)
	local lowerBase = self._framesOffset + lowerIndex * self._frameStride + 4
	local upperBase = self._framesOffset + upperIndex * self._frameStride + 4

	for entityPosition, entityId in self._entityIds do
		local transformOffset = (entityPosition - 1) * TRANSFORM_SIZE
		local a = lowerBase + transformOffset
		local b = upperBase + transformOffset
		result[entityId] = {
			position = copyVector(
				buffer.readf32(self._data, a) + (buffer.readf32(self._data, b) - buffer.readf32(self._data, a)) * alpha,
				buffer.readf32(self._data, a + 4)
					+ (buffer.readf32(self._data, b + 4) - buffer.readf32(self._data, a + 4)) * alpha,
				buffer.readf32(self._data, a + 8)
					+ (buffer.readf32(self._data, b + 8) - buffer.readf32(self._data, a + 8)) * alpha
			),
			rotation = copyVector(
				interpolateAngle(
					dequantizeAngle(buffer.readi16(self._data, a + 12)),
					dequantizeAngle(buffer.readi16(self._data, b + 12)),
					alpha
				),
				interpolateAngle(
					dequantizeAngle(buffer.readi16(self._data, a + 14)),
					dequantizeAngle(buffer.readi16(self._data, b + 14)),
					alpha
				),
				interpolateAngle(
					dequantizeAngle(buffer.readi16(self._data, a + 16)),
					dequantizeAngle(buffer.readi16(self._data, b + 16)),
					alpha
				)
			),
		}
	end
	return result
end

function Playback:_collectEvents(fromTime: number, toTime: number): { ReplayEvent }
	local emitted = {}
	local forward = toTime >= fromTime
	for index, event in self._events do
		local crossed
		if fromTime == toTime then
			crossed = event.time == fromTime
		elseif forward then
			crossed = event.time >= fromTime and event.time <= toTime
		else
			crossed = event.time <= fromTime and event.time >= toTime
		end
		if crossed and not self._eventEmitted[index] then
			self._eventEmitted[index] = true
			table.insert(emitted, { frame = event.frame, time = event.time, tag = event.tag })
		end
	end
	if not forward then
		table.sort(emitted, function(left, right)
			return left.time > right.time
		end)
	end
	return emitted
end

function Playback:update(dt: number): (PoseMap, { ReplayEvent })
	expectFinite(dt, "dt")
	if dt < 0 then
		error("dt must be nonnegative", 2)
	end

	local previousTime = self._time
	if not self._paused then
		self._time = math.clamp(self._time + dt * self._speed, 0, self._duration)
	end
	local events = self:_collectEvents(previousTime, self._time)
	return self:sample(self._time), events
end

function Playback:seek(time: number, emitEvents: boolean?): (number, { ReplayEvent })
	expectFinite(time, "time")
	local previousTime = self._time
	local clampedTime = math.clamp(time, 0, self._duration)

	for index, event in self._events do
		if event.time >= clampedTime then
			self._eventEmitted[index] = nil
		end
	end

	self._time = clampedTime
	local events = {}
	if emitEvents then
		events = self:_collectEvents(previousTime, clampedTime)
	end
	return clampedTime, events
end

local function endpointSlope(v1: number, v2: number, span: number): number
	return (v2 - v1) / span
end

local function timedCatmullRom(
	v0: number,
	v1: number,
	v2: number,
	v3: number,
	t0: number,
	t1: number,
	t2: number,
	t3: number,
	alpha: number
): number
	local span = math.max(t2 - t1, 1e-9)
	local startSlope = if t2 > t0 then (v2 - v0) / (t2 - t0) else endpointSlope(v1, v2, span)
	local endSlope = if t3 > t1 then (v3 - v1) / (t3 - t1) else endpointSlope(v1, v2, span)
	local m1 = startSlope * span
	local m2 = endSlope * span
	local alpha2 = alpha * alpha
	local alpha3 = alpha2 * alpha
	return (2 * v1 - 2 * v2 + m1 + m2) * alpha3 + (-3 * v1 + 3 * v2 - 2 * m1 - m2) * alpha2 + m1 * alpha + v1
end

local function cloneVector(vector: Vector): Vector
	return { x = vector.x, y = vector.y, z = vector.z }
end

local CameraRig = {}
CameraRig.__index = CameraRig

function CameraRig.new(keys: { CameraKey })
	if type(keys) ~= "table" or #keys < 2 then
		error("camera rig requires at least two keys", 2)
	end
	local ordered = table.create(#keys)
	for index, key in keys do
		if type(key) ~= "table" then
			error(`camera key {index} must be a table`, 2)
		end
		expectFinite(key.time, `keys[{index}].time`)
		expectFinite(key.fov, `keys[{index}].fov`)
		validateVector(key.position, `keys[{index}].position`)
		validateVector(key.target, `keys[{index}].target`)
		ordered[index] = {
			time = key.time,
			fov = key.fov,
			position = cloneVector(key.position),
			target = cloneVector(key.target),
		}
	end
	table.sort(ordered, function(left, right)
		return left.time < right.time
	end)
	for index = 2, #ordered do
		if ordered[index].time == ordered[index - 1].time then
			error("camera key times must be unique", 2)
		end
	end

	return setmetatable({
		_keys = ordered,
		_duration = ordered[#ordered].time - ordered[1].time,
		_startTime = ordered[1].time,
	}, CameraRig)
end

function CameraRig:getDuration(): number
	return self._duration
end

function CameraRig:sample(time: number): CameraSample
	expectFinite(time, "time")
	local keys = self._keys
	local localTime = math.clamp(time, 0, self._duration) + self._startTime

	local segment = 1
	for index = 1, #keys - 1 do
		if localTime >= keys[index].time and localTime <= keys[index + 1].time then
			segment = index
			break
		end
	end

	local key0 = keys[math.max(1, segment - 1)]
	local key1 = keys[segment]
	local key2 = keys[math.min(#keys, segment + 1)]
	local key3 = keys[math.min(#keys, segment + 2)]
	local span = math.max(key2.time - key1.time, 1e-9)
	local alpha = math.clamp((localTime - key1.time) / span, 0, 1)

	local function scalar(path: string): number
		return timedCatmullRom(
			key0[path],
			key1[path],
			key2[path],
			key3[path],
			key0.time,
			key1.time,
			key2.time,
			key3.time,
			alpha
		)
	end

	local function vector(path: string): Vector
		return {
			x = timedCatmullRom(
				key0[path].x,
				key1[path].x,
				key2[path].x,
				key3[path].x,
				key0.time,
				key1.time,
				key2.time,
				key3.time,
				alpha
			),
			y = timedCatmullRom(
				key0[path].y,
				key1[path].y,
				key2[path].y,
				key3[path].y,
				key0.time,
				key1.time,
				key2.time,
				key3.time,
				alpha
			),
			z = timedCatmullRom(
				key0[path].z,
				key1[path].z,
				key2[path].z,
				key3[path].z,
				key0.time,
				key1.time,
				key2.time,
				key3.time,
				alpha
			),
		}
	end

	return {
		position = vector("position"),
		target = vector("target"),
		fov = scalar("fov"),
	}
end

local ReplayDirector = {
	Recorder = Recorder,
	Playback = Playback,
	CameraRig = CameraRig,
	wrapAngle = wrapAngle,
}

return table.freeze(ReplayDirector)
