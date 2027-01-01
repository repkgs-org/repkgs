--!strict
-- Checks a pull request against README.md "Pull requests": luau-host tools/pr-format.luau TITLE BODY-FILE.
-- Prints the problems and exits with 1 if there are any. nix/effects.nix copies only this file to the store, so
-- it cannot require other modules

local strings = require "../builder/strings"
local insert = table.insert

type Lines = { string }

local function title_problems(title: string): Lines
	local scope, what = title:match "^([^:%s][^:]*): (%S.*)$"
	if not (scope and what) then
		return { "title: write `<scope>: <what>`" }
	end
	local out: Lines = {}
	local length = utf8.len(title) or #title
	if length > 72 then
		insert(out, `title: {length} characters, 72 at most`)
	end
	if title:find "%.$" then
		insert(out, "title: no period at the end")
	end
	if what:find "^[A-Z][a-z]" then
		insert(out, "title: lower case")
	end
	local lower = what:lower()
	local new = lower:find "^init%f[^%w_]" or lower:find "^add%f[^%w_]" or lower:find "^new package%f[^%w_]"
	if new and not what:find "^new package at %S+$" then
		insert(out, "title: a new package is `<name>: new package at <version>`")
	elseif scope == "updates" and not what:find "^%S.*, %d+ packages$" then
		insert(out, "title: a batch is `updates: <group>, <count> packages`")
	elseif strings.has(what, "->") and not what:find "^%S+ %-> %S+$" then
		insert(out, "title: an update is `<name>: <old> -> <new>`")
	end
	return out
end

local function any(lines: Lines, pattern: string): boolean
	for _, line in lines do
		if line:find(pattern) then
			return true
		end
	end
	return false
end

-- Returns the lines before the first heading, and the lines and order of the `## ` sections
local function parts(body: string): (Lines, { [string]: Lines }, { string })
	local before: Lines = {}
	local by_name: { [string]: Lines }, order: { string } = {}, {}
	local current = before
	for _, line in body:split "\n" do
		if line:sub(1, 3) == "## " then
			local name = line:match "^## (.-)%s*$" :: string
			current = {}
			if not by_name[name] then
				by_name[name] = current
				insert(order, name)
			end
		else
			insert(current, line)
		end
	end
	return before, by_name, order
end

local function body_problems(body: string): Lines
	body = strings.replace(body, "\r", "")
	body = strings.gsub(body, "<!%-%-.-%-%->", "")
	local summary, by_name, order = parts(body)
	local impact, tested = by_name.Impact, by_name.Tested
	local out: Lines = {}
	if not impact then
		insert(out, "description: no `## Impact` part")
	end
	if not tested then
		insert(out, "description: no `## Tested` part")
	end
	if impact and tested and table.find(order, "Impact") :: number > table.find(order, "Tested") :: number then
		insert(out, "description: `## Impact` comes before `## Tested`")
	end
	if not any(summary, "%S") then
		insert(out, "description: no summary before the first heading")
	end
	if impact then
		if not any(impact, "^%- Rebuilds: %d+ of %d+") then
			insert(out, "Impact: `- Rebuilds: <count> of <total>` with numbers")
		end
		if not any(impact, "^%- Platforms: %S") then
			insert(out, "Impact: `- Platforms: ...`")
		end
		local risk = any(impact, "^%- Risk: low%f[^%w_]")
			or any(impact, "^%- Risk: medium%f[^%w_]")
			or any(impact, "^%- Risk: high%f[^%w_]")
		if not risk or any(impact, "low | medium | high") then
			insert(out, "Impact: `- Risk: low`, `medium` or `high`, with one reason")
		end
	end
	if tested and not any(tested, "^%- %[[ xX]%] %S") then
		insert(out, "Tested: one `- [ ]` or `- [x]` line at least")
	end
	return out
end

return function(raw: any, args: { string })
	if #args ~= 2 then
		raw.log "usage: luau-host tools/pr-format.luau TITLE BODY-FILE"
		raw.exit(2)
	end
	local problems = title_problems(args[1])
	for _, problem in body_problems(raw.read(args[2])) do
		insert(problems, problem)
	end
	for _, problem in problems do
		print(`- {problem}`)
	end
	raw.exit(if #problems > 0 then 1 else 0)
end
