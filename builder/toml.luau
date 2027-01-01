--!strict
-- Decodes TOML 1.0 to JSON objects (types.luau) and encodes it. Dates and times stay strings
local strings = require "./strings"
local lists = require "./lists"
local types = require "./types"

local insert = table.insert

local ESCAPES: { [string]: string } =
	{ b = "\b", t = "\t", n = "\n", f = "\f", r = "\r", e = "\27", ['"'] = '"', ["\\"] = "\\" }

-- A table while parsing. `keys` has the order of the file. A `closed` table cannot be extended from elsewhere
type Node = { keys: { string }, values: { [string]: any }, closed: boolean, defined: boolean }
type List = { items: { any }, tables: boolean }

local function node(): Node
	return { keys = {}, values = {}, closed = false, defined = false }
end

local function decode(json: types.Json, text: string): any
	local at = 1

	local function bad(what: string): never
		local _, line = string.gsub(text:sub(1, at - 1), "\n", "")
		return error(`toml: line {line + 1}: {what}`, 0)
	end
	-- Consumes and returns the match at the current position
	local function take(pattern: string): string?
		local from, to = text:find("^" .. pattern, at)
		if not from or not to then
			return nil
		end
		at = to + 1
		return text:sub(from, to)
	end
	local function blank()
		take "[ \t]*"
	end
	-- Skips whitespace, newlines and comments
	local function space()
		repeat
			take "[ \t\r\n]*"
		until not take "#[^\n]*"
	end
	local function set(t: Node, key: string, value: any)
		if t.values[key] ~= nil then
			bad(`{key} comes twice`)
		end
		insert(t.keys, key)
		t.values[key] = value
	end

	local function escape(multiline: boolean): string
		local c = take "." or bad "a text without an end"
		if ESCAPES[c] then
			return ESCAPES[c]
		elseif c == "u" or c == "U" or c == "x" then
			local hex = take(string.rep("%x", if c == "x" then 2 elseif c == "u" then 4 else 8))
			return utf8.char(tonumber(hex or bad "bad escape", 16) :: number)
		elseif multiline and c:find "%s" then
			at -= 1
			if take "[ \t]*\r?\n" then
				take "%s*"
				return ""
			end
		end
		return bad(`bad escape \{c}`)
	end
	local function quoted(): string
		local quote = text:sub(at, at)
		local long = string.rep(quote, 3)
		local multiline = text:sub(at, at + 2) == long
		at += if multiline then 3 else 1
		if multiline then
			take "\r?\n"
		end
		local out: { string } = {}
		local plain = if quote == "'" then "[^'\n]+" else '[^"\\\n]+'
		while true do
			local part = take(plain)
			if part then
				insert(out, part)
			elseif multiline and text:sub(at, at + 2) == long then
				at += 3
				-- Up to two quotes may precede the closing delimiter
				insert(out, take(quote .. quote .. "?") or "")
				return table.concat(out)
			elseif multiline and (take "\n" or take(quote)) then
				insert(out, text:sub(at - 1, at - 1))
			elseif not multiline and take(quote) then
				return table.concat(out)
			elseif quote == '"' and take "\\" then
				insert(out, escape(multiline))
			else
				bad "a text without an end"
			end
		end
	end

	local function keys(): { string }
		local out: { string } = {}
		repeat
			blank()
			local quote = text:find("^[\"']", at)
			insert(out, if quote then quoted() else take "[%w_%-]+" or bad "want a key")
			blank()
		until not take "%."
		return out
	end

	local function scalar(): any
		local word = take "[%w_+%-.:]+" or bad "want a value"
		if word == "true" or word == "false" then
			return word == "true"
		end
		if word:find "^%d%d%d%d%-%d%d%-%d%d" or word:find "^%d%d:%d%d" then
			-- A space may separate date and time
			return word .. (if word:find "^[%d%-]+$" then take " %d%d:[%d:.]+[%dZz+%-:]*" or "" else "")
		end
		local special = word:match "^[+-]?(%l+)$"
		if special == "inf" or special == "nan" then
			return if special == "nan" then 0 / 0 elseif word:sub(1, 1) == "-" then -math.huge else math.huge
		end
		local digits = strings.gsub(word, "(%x)_(%f[%x])", "%1%2")
		local base = ({ ["0x"] = 16, ["0o"] = 8, ["0b"] = 2 } :: { [string]: number })[digits:sub(1, 2)]
		local number = if base
			then tonumber(digits:sub(3), base)
			elseif digits:find "^[+-]?0%d" or not digits:find "^[+-]?%d" then nil
			else tonumber(digits)
		return number or bad(`{word} is no value`)
	end

	local value: () -> any

	-- Returns the table that contains the last key of `path`
	local function descend(from: Node, path: { string }, header: boolean): Node
		local t = from
		for i = 1, #path - 1 do
			local next = t.values[path[i]]
			if next == nil then
				next = node()
				set(t, path[i], next)
			elseif header and next.tables then
				next = next.items[#next.items]
			end
			if type(next) ~= "table" or not next.keys or next.closed or (not header and next.defined) then
				bad(`{path[i]} is no table that can grow`)
			end
			t = next
		end
		return t
	end
	local function pair(t: Node)
		local path = keys()
		if not take "=" then
			bad "want ="
		end
		blank()
		set(descend(t, path, false), path[#path], value())
	end

	local function close(t: Node)
		t.closed = true
		for _, v in t.values do
			if type(v) == "table" and v.keys then
				close(v)
			end
		end
	end
	function value(): any
		if text:find("^[\"']", at) then
			return quoted()
		elseif take "%[" then
			local list: List = { items = {}, tables = false }
			space()
			while not take "%]" do
				insert(list.items, value())
				space()
				if not take "," and text:sub(at, at) ~= "]" then
					bad "want , or ]"
				end
				space()
			end
			return list
		elseif take "{" then
			local t = node()
			space()
			while not take "}" do
				pair(t)
				space()
				if not take "," and text:sub(at, at) ~= "}" then
					bad "want , or }"
				end
				space()
			end
			close(t)
			return t
		end
		return scalar()
	end

	local function header(root: Node): Node
		local array = take "%[%[" ~= nil
		if not array then
			take "%["
		end
		local path = keys()
		if not take(if array then "%]%]" else "%]") then
			bad "want ]"
		end
		local t, last = descend(root, path, true), path[#path]
		local there = t.values[last]
		if array then
			if there == nil then
				there = { items = {}, tables = true } :: List
				set(t, last, there)
			elseif type(there) ~= "table" or not there.tables then
				bad(`{last} is no list of tables`)
			end
			local new = node()
			insert(there.items, new)
			return new
		end
		if there == nil then
			there = node()
			set(t, last, there)
		elseif type(there) ~= "table" or not there.keys or there.closed or there.defined then
			bad(`{last} comes twice`)
		end
		there.defined = true
		return there
	end

	local function finished(v: any): any
		if type(v) ~= "table" then
			return v
		elseif v.items then
			return lists.map(v.items, finished)
		end
		return json.object(lists.map(v.keys, function(k: string): { any }
			return { k, finished(v.values[k]) }
		end))
	end

	local root = node()
	local t = root
	space()
	while at <= #text do
		if text:sub(at, at) == "[" then
			t = header(root)
		else
			pair(t)
		end
		blank()
		take "#[^\n]*"
		if at <= #text and not take "\r?\n" then
			bad "want the end of the line"
		end
		space()
	end
	return finished(root)
end

-- JSON objects keep their order, other tables with string keys are sorted, and a plain {} is a list. JSON
-- string escapes are valid in TOML
local function encode(json: types.Json, root: any): string
	local out: { string } = {}
	local function key(k: string): string
		return if k:find "^[%w_%-]+$" then k else json.encode(k)
	end
	local function is_table(v: any): boolean
		return type(v) == "table" and (getmetatable(v) ~= nil or type((next(v))) == "string")
	end
	local function names(t: any): { string }
		if not getmetatable(t) then
			return lists.keys(t)
		end
		local out: { string } = {}
		for name in t do
			insert(out, name)
		end
		return out
	end
	local function inline(v: any): string
		if is_table(v) then
			local pairs = lists.map(names(v), function(name)
				return `{key(name)} = {inline(v[name])}`
			end)
			return `\{ {table.concat(pairs, ", ")} }`
		elseif type(v) == "table" then
			return `[{table.concat(lists.map(v :: { any }, inline), ", ")}]`
		end
		return json.encode(v)
	end
	-- Values must come before subtables, because a [header] ends the current table
	local function section(t: any, path: string)
		for _, name in names(t) do
			if not is_table(t[name]) then
				insert(out, `{key(name)} = {inline(t[name])}`)
			end
		end
		for _, name in names(t) do
			if is_table(t[name]) then
				local full = path .. key(name)
				insert(out, `\n[{full}]`)
				section(t[name], full .. ".")
			end
		end
	end
	section(root, "")
	return table.concat(out, "\n") .. "\n"
end

return function(json: types.Json): { decode: (string) -> any, encode: (any) -> string }
	return {
		decode = function(text)
			return decode(json, text)
		end,
		encode = function(value)
			return encode(json, value)
		end,
	}
end
