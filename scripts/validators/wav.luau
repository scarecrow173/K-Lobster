--!strict

local fs = require("@lune/fs")
local reporter = require("./reporter")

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
	local offset, alignment, dataSize = 12, nil, nil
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
			local format = buffer.readu16(b, start)
			local channels = buffer.readu16(b, start + 2)
			local rate = buffer.readu32(b, start + 4)
			local bytesPerSecond = buffer.readu32(b, start + 8)
			alignment = buffer.readu16(b, start + 12)
			local bits = buffer.readu16(b, start + 14)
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
		end
	end
	if not alignment or not dataSize or dataSize == 0 or dataSize % alignment ~= 0 then
		invalid("Missing format, empty audio or incomplete sample frame")
	end
end
