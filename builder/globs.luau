--!strict
-- Globs: `*` and `?` stop at `/`, `**` does not, `{a,b}` is an alternative, `[a-z]` and `[!a-z]` are character
-- sets
local lists = require "./lists"
local strings = require "./strings"

local insert = table.insert

local globs = {}

-- Expands `{a,b}` into one glob per alternative
local function braces(glob: string): { string }
	local open = glob:find("{", 1, true)
	if not open then
		return { glob }
	end
	local depth, from = 0, open + 1
	local parts: { string } = {}
	for i = open, #glob do
		local c = glob:sub(i, i)
		if c == "{" then
			depth += 1
		elseif c == "}" then
			depth -= 1
		end
		if (c == "," and depth == 1) or depth == 0 then
			insert(parts, glob:sub(from, i - 1))
			from = i + 1
		end
		if depth == 0 then
			local out: { string } = {}
			for _, part in parts do
				out = lists.concat(out, braces(glob:sub(1, open - 1) .. part .. glob:sub(i + 1)))
			end
			return out
		end
	end
	return error(`glob {glob}: a brace is not closed`, 0)
end

-- Also expands `**/` to nothing, because it may match zero directories and Luau patterns cannot express that
function globs.expand(glob: string): { string }
	local more = strings.replace("/" .. glob, "/**/", "/{,**/}")
	return lists.unique(braces(more:sub(2)))
end

function globs.magic(glob: string): boolean
	return glob:find "[*?%[]" ~= nil
end

-- Converts a glob without braces to a Luau pattern
function globs.pattern(glob: string): string
	local out: { string } = { "^" }
	local i = 1
	while i <= #glob do
		local c = glob:sub(i, i)
		local close = if c == "[" then glob:find("]", i + 2, true) else nil
		if glob:sub(i, i + 1) == "**" then
			insert(out, ".*")
			i += 1
		elseif c == "*" then
			insert(out, "[^/]*")
		elseif c == "?" then
			insert(out, "[^/]")
		elseif close then
			local set = strings.gsub(glob:sub(i + 1, close - 1), "[%%%^%]]", "%%%0")
			insert(out, `[{strings.gsub(set, "^!", "^")}]`)
			i = close
		else
			insert(out, strings.gsub(c, "%p", "%%%0"))
		end
		i += 1
	end
	insert(out, "$")
	return table.concat(out)
end

-- A glob without `/` ("*.la") matches the file name, any other the path relative to the directory. "!*.o" excludes
function globs.matcher(list: { string }): (rel: string) -> boolean
	assert(#list > 0, "an empty list of globs")
	local rules = lists.map(list, function(glob)
		local take = not strings.starts(glob, "!")
		local patterns = lists.map(globs.expand(if take then glob else glob:sub(2)), globs.pattern)
		return { patterns = patterns, name = not strings.has(glob, "/"), take = take }
	end)
	return function(rel)
		-- The last matching rule wins. If the list starts with an exclusion, everything else is included
		local take = not rules[1].take
		local name = strings.basename(rel)
		for _, rule in rules do
			for _, p in rule.patterns do
				if string.match(if rule.name then name else rel, p) then
					take = rule.take
					break
				end
			end
		end
		return take
	end
end

return globs
