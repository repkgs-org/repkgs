--!strict
-- String helpers missing from Luau's `string`. All of them take plain text, only `gsub` takes a pattern
local types = require "./types"

local strings = {}

function strings.starts(s: string, with: string): boolean
	return s:sub(1, #with) == with
end

function strings.ends(s: string, with: string): boolean
	return with == "" or s:sub(-#with) == with
end

function strings.cut_end(s: string, ending: string): string
	return if strings.ends(s, ending) then s:sub(1, #s - #ending) else s
end

function strings.trim(s: string): string
	return s:match "^%s*(.*%S)" or ""
end

-- For names that are not files on disk, such as in URLs, archives and ELF headers. A `Path` has `.name`
function strings.basename(path: string): string
	return path:match "([^/]*)/*$" :: string
end

-- A trailing newline does not add an empty line
function strings.lines(text: string): { string }
	return if text == "" then {} else strings.cut_end(text, "\n"):split "\n"
end

-- `string.gsub` also returns a count, which would slip into argument lists
function strings.gsub(
	s: string,
	pattern: string,
	to: string | { [string]: string } | (...string) -> string?,
	most: number?
): string
	return (string.gsub(s, pattern, to :: any, most))
end

function strings.has(s: string, part: string): boolean
	return s:find(part, 1, true) ~= nil
end

function strings.replace(s: string, from: types.Text, to: types.Text): string
	return table.concat(s:split(tostring(from)), tostring(to))
end

-- Splits a literal at spaces: `local w = strings.words`, then `w "bin lib share"`
function strings.words(s: string): { string }
	local out: { string } = {}
	for w in string.gmatch(s, "%S+") do
		table.insert(out, w)
	end
	return out
end

function strings.hex(bytes: string): string
	return (string.gsub(bytes, ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end

local BASE64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
function strings.base64_decode(s: string): string
	local digits, pad = string.match(s, "^([%w+/]*)(=*)$")
	assert(digits and pad and #s % 4 == 0 and #pad <= 2, "no base64: " .. s)
	local out: { string } = {}
	local bits, value = 0, 0
	for c in string.gmatch(digits, ".") do
		value = value * 64 + (BASE64:find(c, 1, true) :: number) - 1
		bits += 6
		if bits >= 8 then
			bits -= 8
			table.insert(out, string.char(value // 2 ^ bits))
			value %= 2 ^ bits
		end
	end
	return table.concat(out)
end

return strings
