--!strict

local files = require("../files")
local fs = require("@lune/fs")
local reporter = require("./reporter")

local services = {
	ContextActionService = true,
	UserInputService = true,
}

local reason =
	"生の入力サービスが直接参照されているため、Auto Play / Agentic Play / Replay が動作しなくなります。"
local expect = "すべてのプレイヤー入力は `packages/action-bus` を経由して購読すること。"
local fix = "直接参照を削除し、`ActionBus` にアクションを定義して購読してください。"

type Token = {
	kind: string,
	value: string,
	line: number,
}

local function longBracket(text: string, position: number): (number?, number?)
	local level = 0
	local index = position + 1
	while text:sub(index, index) == "=" do
		level += 1
		index += 1
	end
	if text:sub(position, position) ~= "[" or text:sub(index, index) ~= "[" then
		return nil, nil
	end
	return level, index + 1
end

local function skipLongBracket(text: string, position: number, level: number, line: number): (number, number, string)
	local close = "]" .. string.rep("=", level) .. "]"
	local closeStart, closeEnd = text:find(close, position, true)
	local finish = closeEnd or #text
	local content = text:sub(position, if closeStart then closeStart - 1 else finish)
	local _, newlines = text:sub(position, finish):gsub("\n", "")
	return finish + 1, line + newlines, content
end

local function token(tokens: { Token }, kind: string, value: string, line: number)
	table.insert(tokens, { kind = kind, value = value, line = line })
end

local function lex(text: string): { Token }
	local tokens = {}
	local line = 1
	local position = 1
	local length = #text
	while position <= length do
		local char = text:sub(position, position)
		if char == "\n" then
			line += 1
			position += 1
		elseif char:match("%s") then
			position += 1
		elseif char == "-" and text:sub(position + 1, position + 1) == "-" then
			local level, contentStart = longBracket(text, position + 2)
			if level and contentStart then
				position, line = skipLongBracket(text, contentStart, level, line)
			else
				local newline = text:find("\n", position + 2, true)
				position = if newline then newline else length + 1
			end
		elseif char == '"' or char == "'" or char == "`" then
			local quote = char
			local tokenLine = line
			local valueStart = position + 1
			local index = valueStart
			while index <= length do
				local current = text:sub(index, index)
				if current == "\\" then
					if text:sub(index + 1, index + 1) == "\n" then
						line += 1
					end
					index += 2
				elseif current == quote then
					break
				else
					if current == "\n" then
						line += 1
					end
					index += 1
				end
			end
			token(tokens, "string", text:sub(valueStart, index - 1), tokenLine)
			position = if index <= length then index + 1 else length + 1
		elseif char == "[" then
			local level, contentStart = longBracket(text, position)
			if level and contentStart then
				local nextPosition, nextLine, content = skipLongBracket(text, contentStart, level, line)
				token(tokens, "string", content, line)
				position, line = nextPosition, nextLine
			else
				token(tokens, "symbol", char, line)
				position += 1
			end
		elseif char:match("[%a_]") then
			local finish = position + 1
			while text:sub(finish, finish):match("[%w_]") do
				finish += 1
			end
			token(tokens, "identifier", text:sub(position, finish - 1), line)
			position = finish
		elseif char == "." and text:sub(position + 1, position + 1) == "." then
			if text:sub(position + 2, position + 2) == "." then
				token(tokens, "symbol", "...", line)
				position += 3
			else
				token(tokens, "symbol", "..", line)
				position += 2
			end
		else
			token(tokens, "symbol", char, line)
			position += 1
		end
	end
	return tokens
end

local function violation(path: string, line: number, report: reporter.Report)
	report("ARCH_INPUT_01", `{path}:{line}`, reason, expect, fix)
end

local function quotedServiceArgument(tokens: { Token }, start: number): Token?
	local item = tokens[start]
	if item and item.kind == "string" then
		return item
	end
	if not item or item.value ~= "(" then
		return nil
	end
	local cursor = start + 1
	while tokens[cursor] and tokens[cursor].value == "(" do
		cursor += 1
	end
	local argument = tokens[cursor]
	if argument and argument.kind == "string" then
		return argument
	end
	return nil
end

local function scanText(path: string, text: string, report: reporter.Report)
	local tokens = lex(text)
	for index, item in tokens do
		if item.kind == "identifier" and services[item.value] then
			local separator = tokens[index + 1]
			if separator and separator.value == "." then
				violation(path, item.line, report)
			elseif separator and separator.value == ":" then
				local method = tokens[index + 2]
				local arguments = tokens[index + 3]
				if
					method
					and method.kind == "identifier"
					and arguments
					and (arguments.value == "(" or arguments.value == "{" or arguments.kind == "string")
				then
					violation(path, item.line, report)
				end
			end
		end
		if item.kind == "identifier" and item.value == "GetService" then
			local separator = tokens[index - 1]
			local argument = quotedServiceArgument(tokens, index + 1)
			if
				separator
				and (separator.value == "." or separator.value == ":")
				and argument
				and services[argument.value]
			then
				violation(path, item.line, report)
			end
		end
	end
end

local function scan(root: string, report: reporter.Report)
	if not fs.isDir(root) then
		return
	end
	files.walk(root, function(path, name)
		if name:match("%.luau$") then
			scanText(path, fs.readFile(path), report)
		end
	end, true)
end

return { scan = scan }
