--!strict
-- Parses the subset of YAML in pnpm-lock.yaml into JSON objects (types.luau): block and flow collections,
-- single-line and block strings, and comments. Anything else is an error instead of a guess. Several documents
-- give a list, because pnpm writes a separate one for its own version
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Line = { indent: number, text: string, n: number }

local ESCAPES: { [string]: string } = {
	["0"] = "\0",
	a = "\a",
	b = "\b",
	t = "\t",
	n = "\n",
	v = "\v",
	f = "\f",
	r = "\r",
	e = "\27",
	[" "] = " ",
	['"'] = '"',
	["/"] = "/",
	["\\"] = "\\",
	N = "\u{85}",
	_ = "\u{a0}",
	L = "\u{2028}",
	P = "\u{2029}",
}
local HEX: { [string]: number } = { x = 2, u = 4, U = 8 }

local WORDS: { [string]: boolean } =
	{ ["true"] = true, True = true, TRUE = true, ["false"] = false, False = false, FALSE = false }
local NULL = { "", "~", "null", "Null", "NULL" }

-- Unlike strings.trim, only removes what YAML counts as white space, which excludes newlines
local function trim(s: string): string
	return s:match "^[ \t]*(.-)[ \t]*$" :: string
end

local function is_item(text: string): boolean
	return text == "-" or text:find "^%-[ \t]" ~= nil
end

-- Joins the lines of a `>` block. Newlines become spaces, except next to an indented line. Each empty line
-- becomes a newline
local function folded(lines: { string }): string
	local out: { string } = {}
	local before: string? = nil -- last non-empty line
	local empty = 0
	for _, line in lines do
		if line == "" then
			empty += 1
			continue
		end
		local breaks = empty
		if before and (before:find "^[ \t]" or line:find "^[ \t]") then
			breaks += 1
		end
		insert(out, if before and breaks == 0 then " " else string.rep("\n", breaks))
		insert(out, line)
		before, empty = line, 0
	end
	return table.concat(out)
end

-- Parses one document. `before` is the number of lines above it, for error messages
local function document(json: types.Json, raw: { string }, before: number): any
	local at = 1 -- index into `raw`
	local here: Line? = nil -- unread part of the current line

	local function bad(what: string, line: Line?): never
		return error(`yaml: line {before + (if line then line.n else math.min(at, #raw))}: {what}`, 0)
	end
	-- Returns the next line with content, without consuming it
	local function peek(): Line?
		while not here and raw[at] do
			local spaces = string.match(raw[at], "^ *") :: string
			local rest = strings.gsub(string.sub(raw[at], #spaces + 1), "[ \t]+$", "")
			if rest == "" or strings.starts(rest, "#") then
				at += 1
			elseif strings.starts(rest, "\t") then
				bad "a tab in the indentation"
			elseif spaces == "" and (rest:find "^%-%-%-" or rest:find "^%.%.%." or rest:find "^%%") then
				bad(`{rest} is not supported here`)
			else
				here = { indent = #spaces, text = rest, n = at }
			end
		end
		return here
	end
	local function skip()
		here = nil
		at += 1
	end
	-- Treats the rest of `line` as a line of its own, indented to its column
	local function descend(line: Line, rest: string)
		if rest == "" then
			skip()
		else
			here = { indent = line.indent + #line.text - #rest, text = rest, n = line.n }
		end
	end

	-- Converts an unquoted scalar
	local function resolve(text: string): any
		if table.find(NULL, text) then
			return nil
		elseif WORDS[text] ~= nil then
			return WORDS[text]
		end
		local digits = strings.gsub(text, "^[+-]", "")
		if digits:find "^0x%x+$" or digits:find "^0o[0-7]+$" or table.find({ ".inf", ".nan" }, digits:lower()) then
			bad(`the number {text} is not supported here`)
		end
		local number = digits:find "^%.?%d[%d.]*$" or digits:find "^%.?%d[%d.]*[eE][+-]?%d+$"
		-- Values such as 007 and 1.2.3 are strings
		return if number and not digits:find "^0%d" then tonumber(text) or text else text
	end

	-- Returns the character for an escape sequence and the length of the sequence
	local function escape(s: string): (string, number)
		local c = s:sub(1, 1)
		local size = HEX[c]
		if not size then
			return ESCAPES[c] or bad(`bad escape \{c}`), 1
		end
		local hex = s:sub(2, 1 + size)
		local code = if #hex == size and not hex:find "%X" then tonumber(hex, 16) else nil
		if not code or code > 0x10ffff or (code >= 0xd800 and code < 0xe000) then
			return bad(`bad escape \{c}{hex}`), 0
		end
		return utf8.char(code), 1 + size
	end

	-- `quoted`, `plain` and `flow` parse from the start of `s` and also return the unread rest
	local function quoted(s: string): (string, string)
		local quote = s:sub(1, 1)
		local out: { string } = {}
		local i = 2
		while i <= #s do
			local c = s:sub(i, i)
			if quote == "'" and s:sub(i, i + 1) == "''" then
				i += 1
			elseif c == quote then
				return table.concat(out), s:sub(i + 1)
			elseif quote == '"' and c == "\\" then
				local size
				c, size = escape(s:sub(i + 1))
				i += size
			end
			insert(out, c)
			i += 1
		end
		return bad "a text that does not end in its line", ""
	end
	-- Ends at a comma, a colon followed by a space, a comment or a bracket
	local function plain(s: string): (string, string)
		if s:find "^[&*!|>%%@`]" then
			bad(`{s:sub(1, 1)} is not supported here`)
		end
		local stop = #s + 1
		for _, p in { "[,%[%]{}]", ":[ \t,%[%]{}]", ":$", "[ \t]#" } do
			stop = math.min(stop, s:find(p) or stop)
		end
		if stop == 1 then
			bad "want a value"
		end
		return trim(s:sub(1, stop - 1)), s:sub(stop)
	end
	-- Skips to the next token of a flow collection, which may be on a later line
	local function inside(s: string): string
		s = trim(s)
		while s == "" or strings.starts(s, "#") do
			skip()
			s = trim(raw[at] or bad "a collection without an end")
		end
		return s
	end
	local function flow(s: string): (any, string)
		local open = s:sub(1, 1)
		if open == '"' or open == "'" then
			return quoted(s)
		elseif open ~= "[" and open ~= "{" then
			local text, rest = plain(s)
			return resolve(text), rest
		end
		local close = if open == "[" then "]" else "}"
		local items: { any } = {}
		s = inside(s:sub(2))
		while not strings.starts(s, close) do
			local item: any
			if open == "[" then
				item, s = flow(s)
				if item == nil then
					bad "null in a list"
				end
			else
				local key: string, value: any = "", nil
				if s:find "^[\"']" then
					key, s = quoted(s)
				else
					key, s = plain(s)
				end
				s = inside(s)
				if strings.starts(s, ":") then
					s = inside(s:sub(2))
					if not s:find "^[,}]" then
						value, s = flow(s)
					end
				end
				item = { key, value } :: { any }
			end
			insert(items, item)
			s = inside(s)
			if strings.starts(s, ",") then
				s = inside(s:sub(2))
			elseif not strings.starts(s, close) then
				bad(`want , or {close}`)
			end
		end
		return if open == "{" then json.object(items) else items, s:sub(2)
	end

	-- Reads a `|` or `>` block. `marks` is its header, for example `|-` or `>2`
	local function block_text(marks: string, parent: number): string
		local style, chomp, digit = marks:match "^([|>])([+-]?)(%d?)$"
		if not style then
			style, digit, chomp = marks:match "^([|>])(%d)([+-]?)$"
		end
		if not style then
			bad(`{marks} is no block`)
		end
		skip()
		local indent = if digit ~= "" then parent + (tonumber(digit) :: number) else nil
		local lines: { string } = {}
		while raw[at] do
			local spaces = #(string.match(raw[at], "^ *") :: string)
			if spaces < #raw[at] then
				indent = indent or spaces
				if spaces <= parent or spaces < (indent :: number) then
					break
				end
			end
			insert(lines, if indent then string.sub(raw[at], indent + 1) else "")
			at += 1
		end
		local tail = 0
		while #lines > 0 and lines[#lines] == "" do
			table.remove(lines)
			tail += 1
		end
		-- The empty last element after the file's final newline is not a line
		if not raw[at] then
			tail = math.max(tail - 1, 0)
		end
		local out = if style == ">" then folded(lines) else table.concat(lines, "\n")
		if chomp == "+" then
			return out .. string.rep("\n", if out == "" then tail else tail + 1)
		end
		return if chomp == "-" or out == "" then out else out .. "\n"
	end

	-- Splits `key: value`. Returns nil when `s` has no key
	local function split_key(s: string): (string?, string)
		if s:find "^[\"']" then
			local key, rest = quoted(s)
			local value = rest:match "^[ \t]*:[ \t]+(.*)$" or rest:match "^[ \t]*:$" and ""
			if value then
				return key, value
			end
			return nil, s
		elseif s:find "^[%[{&*!|>%%@`#]" then
			return nil, s
		end
		local colon = s:find ":[ \t]" or s:find ":$"
		local comment = s:find "[ \t]#"
		if not colon or (comment and comment < colon) then
			return nil, s
		end
		return trim(s:sub(1, colon - 1)), trim(s:sub(colon + 1))
	end

	local block: (parent: number) -> any

	-- Parses the rest of a line, or the deeper lines below if the rest is empty
	local function value(rest: string, parent: number): any
		if rest == "" or strings.starts(rest, "#") then
			skip()
			return block(parent)
		elseif rest:find "^[|>]" then
			return block_text(strings.gsub(rest, "[ \t]+#.*$", ""), parent)
		elseif rest:find "^[\"'%[{]" then
			local v, behind = flow(rest)
			if trim(behind) ~= "" and not behind:find "^[ \t]+#" then
				bad(`{behind} behind a value`)
			end
			skip()
			return v
		elseif rest:find "^[&*!%%@`]" then
			bad(`{rest:sub(1, 1)} is not supported here`)
		elseif rest:find ":[ \t]" or rest:find ":$" then
			bad "a key inside of a value"
		end
		local v = resolve(strings.gsub(rest, "[ \t]+#.*$", ""))
		skip()
		return v
	end

	local function sequence(indent: number): { any }
		local out: { any } = {}
		while true do
			local line = peek()
			-- A list may have the same indentation as its key, so the next key ends it
			if not line or line.indent < indent or (line.indent == indent and not is_item(line.text)) then
				return out
			elseif line.indent > indent then
				bad("deeper than the list it is in", line)
			end
			descend(line, trim(line.text:sub(2)))
			local item = block(indent)
			if item == nil then
				bad("null in a list", line)
			end
			insert(out, item)
		end
	end

	local function mapping(indent: number): any
		local out: { { any } } = {}
		local seen: { [string]: boolean } = {}
		while true do
			local line = peek()
			if not line or line.indent < indent then
				return json.object(out)
			elseif line.indent > indent then
				bad("deeper than the keys before it", line)
			end
			local key, rest = split_key(line.text)
			-- Long keys use `? key` and `: value` on separate lines
			local long = line.text:match "^%?[ \t]+(.*)$"
			if long then
				key = tostring(value(long, indent))
			end
			if not key then
				return bad(`want a key: {line.text}`, line)
			elseif seen[key] then
				bad(`{key} comes twice`, line)
			end
			seen[key] = true

			local v
			if long then
				local second = peek()
				if not second or second.indent ~= indent or not second.text:find "^:[ \t]" then
					return bad("want : after ? key", line)
				end
				descend(second, trim(second.text:sub(2)))
				v = block(indent)
			elseif rest == "" or strings.starts(rest, "#") then
				skip()
				local next = peek()
				v = if next and next.indent == indent and is_item(next.text) then sequence(indent) else block(indent)
			else
				v = value(rest, indent)
			end
			insert(out, { key, v })
		end
	end

	-- Parses the lines that are indented deeper than `parent`
	function block(parent): any
		local line = peek()
		if not line or line.indent <= parent then
			return nil
		elseif is_item(line.text) then
			return sequence(line.indent)
		elseif split_key(line.text) or line.text:find "^%?[ \t]" then
			return mapping(line.indent)
		end
		return value(line.text, parent)
	end

	local out = block(-1)
	local left = peek()
	if left then
		bad("want the end", left)
	end
	return out
end

local function decode(json: types.Json, text: string): any
	local documents: { any } = {}
	local all = string.split(strings.replace(text, "\r\n", "\n"), "\n")
	local first = 1
	for i = 1, #all + 1 do
		if all[i] and not all[i]:find "^%-%-%-[ \t]*$" then
			continue
		end
		local lines = table.move(all, first, i - 1, 1, {} :: { string })
		-- Only comments may precede the first ---, and those are not a document
		local filled = lists.any(lines, function(line: string)
			return line:find "^[ \t]*[^# \t]" ~= nil
		end)
		if filled then
			insert(documents, document(json, lines, first - 1) :: any)
		end
		first = i + 1
	end
	return if #documents > 1 then documents else documents[1]
end

return function(json: types.Json): types.Yaml
	return {
		decode = function(text)
			return decode(json, text)
		end,
	}
end
