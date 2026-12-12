--!strict

local fs = require("@lune/fs")
local reporter = require("./reporter")

local function normalizedPcm(b: buffer, offset: number, format: number, bits: number): number
	if format == 3 then
		if bits == 32 then
			return buffer.readf32(b, offset)
		end
		return buffer.readf64(b, offset)
	end
	if bits == 8 then
		return (buffer.readu8(b, offset) - 128) / 128
	elseif bits == 16 then
		return buffer.readi16(b, offset) / 32768
	elseif bits == 24 then
		local value = buffer.readu8(b, offset)
			+ buffer.readu8(b, offset + 1) * 256
			+ buffer.readu8(b, offset + 2) * 65536
		if value >= 8388608 then
			value -= 16777216
		end
		return value / 8388608
	end
	return buffer.readi32(b, offset) / 2147483648
end

local function analyzeBgm(
	path: string,
	b: buffer,
	format: number,
	channels: number,
	bits: number,
	alignment: number,
	dataStart: number,
	dataSize: number,
	report: reporter.Report
)
	local bytesPerSample = bits / 8
	local frames = dataSize / alignment
	local peak = 0
	local first = table.create(channels, 0)
	local last = table.create(channels, 0)
	for frame = 0, frames - 1 do
		local frameStart = dataStart + frame * alignment
		for channel = 1, channels do
			local sample = normalizedPcm(b, frameStart + (channel - 1) * bytesPerSample, format, bits)
			peak = math.max(peak, math.abs(sample))
			if frame == 0 then
				first[channel] = sample
			elseif frame == frames - 1 then
				last[channel] = sample
			end
		end
	end
	if peak >= 0.999 then
		report(
			"WAV_CLIP",
			path,
			`Peak amplitude {string.format("%.4f", peak)} reaches the hard clipping region`,
			"All samples below 0.999 full scale",
			"Lower the master gain or limiter ceiling, then export the loop again."
		)
	end
	local boundary = 0
	for channel = 1, channels do
		boundary = math.max(boundary, math.abs(first[channel] - last[channel]))
	end
	if boundary > 0.01 then
		report(
			"WAV_LOOP_BOUNDARY",
			path,
			`Endpoint amplitude step {string.format("%.4f", boundary)}`,
			"Endpoint step <= 0.01 full scale",
			"Wrap-around tail 処理またはゼロクロス整合を行ってください"
		)
	end
end

return function(path: string, report: reporter.Report)
	local size = fs.metadata(path).size
	if size > 5 * 1024 * 1024 then
		report("WAV_SIZE", path, `{size} bytes`, "At most 5 MiB", "Trim the sound or export fewer channels.")
		return
	end
	local b = buffer.fromstring(fs.readFile(path))
	local function invalid(reason: string)
		report(
			"WAV_FORMAT",
			path,
			reason,
			"RIFF/WAVE with complete fmt and data chunks, PCM or IEEE float",
			"Re-export as 16-bit PCM WAV at 44100 or 48000 Hz."
		)
	end
	if
		size < 12
		or buffer.readstring(b, 0, 4) ~= "RIFF"
		or buffer.readstring(b, 8, 4) ~= "WAVE"
		or buffer.readu32(b, 4) + 8 ~= size
	then
		return invalid("Invalid RIFF/WAVE signature or file length")
	end
	local offset = 12
	local alignment = nil
	local dataSize = nil
	local dataStart = nil
	local format = nil
	local channels = nil
	local bits = nil
	while offset < size do
		if offset + 8 > size then
			return invalid("Truncated chunk header")
		end
		local id = buffer.readstring(b, offset, 4)
		local length = buffer.readu32(b, offset + 4)
		local start = offset + 8
		offset = start + length + length % 2
		if offset > size then
			return invalid(`Chunk at byte {start - 8} exceeds file length`)
		end
		if id == "fmt " then
			if length < 16 or alignment then
				return invalid("Short or duplicate fmt chunk")
			end
			format = buffer.readu16(b, start)
			channels = buffer.readu16(b, start + 2)
			local rate = buffer.readu32(b, start + 4)
			local bytesPerSecond = buffer.readu32(b, start + 8)
			alignment = buffer.readu16(b, start + 12)
			bits = buffer.readu16(b, start + 14)
			if rate ~= 44100 and rate ~= 48000 then
				report(
					"WAV_RATE",
					path,
					`{rate} Hz`,
					"44100 or 48000 Hz",
					"Resample the source to 48000 Hz and export again."
				)
			end
			local pcm = format == 1 and table.find({ 8, 16, 24, 32 }, bits)
			local float = format == 3 and (bits == 32 or bits == 64)
			if
				not (pcm or float)
				or channels == 0
				or alignment ~= channels * bits / 8
				or bytesPerSecond ~= rate * alignment
			then
				return invalid(
					`Inconsistent format={format}, channels={channels}, bits={bits}, alignment={alignment}, byteRate={bytesPerSecond}`
				)
			end
		elseif id == "data" then
			if dataSize then
				return invalid("Duplicate data chunk")
			end
			dataSize = length
			dataStart = start
		end
	end
	if not alignment or not dataSize or dataSize == 0 or dataSize % alignment ~= 0 then
		return invalid("Missing format, empty audio or incomplete sample frame")
	end
	local filename = path:match("([^/\\]+)$") or path
	if filename:sub(1, 4) == "bgm_" then
		analyzeBgm(path, b, format, channels, bits, alignment, dataStart, dataSize, report)
	end
end
