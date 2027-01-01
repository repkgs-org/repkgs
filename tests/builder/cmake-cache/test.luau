--!strict
-- cmake.luau must read CMakeCache.txt as cmake writes it (cmCacheManager::OutputKey and OutputValue)
local strings = require "@builder/strings"
local check = require "@builder/check"
local cmake = require "@builder/systems/cmake"
local types = require "@builder/types"

local w = strings.words

return function(b: types.Build, t: check.Check)
	local cache = {
		"# comment",
		"//help text",
		"FOO:INTERNAL=1",
		"BAR:STRING=not internal",
		'"odd:key":INTERNAL=a=b;c',
		"TRAIL:INTERNAL='v '",
		"P:INTERNAL=/nix/store/x/include;/nix/store/y/include",
		"E:INTERNAL=",
		"CR:INTERNAL=z\r",
	}
	local file = b.cwd / "CMakeCache.txt"
	file:write(table.concat(cache, "\n") .. "\n")
	local names: { string }, values: { [string]: string } = {}, {}
	for _, entry in cmake.internal_entries(file:lines()) do
		table.insert(names, entry.name)
		values[entry.name] = entry.value
	end
	t.eq("only INTERNAL entries", names, w "FOO odd:key TRAIL P E CR")
	t.eq("quoted key with a colon", values["odd:key"], "a=b;c")
	t.eq("single quotes around a trailing blank removed", values.TRAIL, "v ")
	t.eq("paths and lists verbatim", values.P, "/nix/store/x/include;/nix/store/y/include")
	t.eq("empty value", values.E, "")
	t.eq("trailing CR dropped", values.CR, "z")
end
