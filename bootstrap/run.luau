--!strict
-- The entry point of every recipe: luau-host run.luau RECIPE, a path from the root of the tree without .luau.
-- The attributes of the derivation are in b.attrs and in the environment, where list items are separated by
-- spaces
local host = require "../builder/host"
local lib = require "./lib"
local lists = require "../builder/lists"
local strings = require "../builder/strings"
local types = require "../builder/types"

type Path = types.Path

-- The compile cache compares files by content, so it must know every store path that headers in a depfile can
-- come from: the inputs of the recipe and the targets of the links in the sysroot
local function store_roots(b: lib.Recipe): string
	local roots: { string } = {}
	for name in b.attrs do
		local text = b.env[name]
		if text and name ~= "PATH" and strings.has(text, `{b.env.NIX_STORE}/`) then
			table.insert(roots, text)
		end
	end
	if b.attrs.sysroot then
		table.insert(roots, (b.path(b.attrs.sysroot) / "roots"):read()) -- written by sysroot.luau
	end
	return table.concat(roots, " ")
end

-- Each line is tool, outcome, subject and milliseconds, separated by tabs
local function log_cache(b: lib.Recipe, log: Path)
	local outcomes = lists.map(log:lines(), function(line: string): string
		return line:split("\t")[2]
	end)
	local groups = lists.group(lists.without(outcomes, { "query" }), tostring)
	local counts = lists.map(groups, function(g: { key: string, items: { string } }): string
		return `{g.key}={#g.items}`
	end)
	table.sort(counts)
	b.log("cache", table.concat(counts, " "))
end

return function(raw: any, args: { string })
	local b: lib.Recipe = host(raw) :: any
	b.attrs = b.json.read(b.env.NIX_ATTRS_JSON_FILE)
	for name, value in b.attrs do
		if name ~= "outputs" and name ~= "args" and name ~= "builder" then
			b.env[name] = if type(value) == "table" then table.concat(value, " ") else tostring(value)
		end
	end
	b.out = b.path(b.attrs.outputs.out)
	b.top = b.path(b.env.NIX_BUILD_TOP)
	b.cwd = b.top
	-- Nix uses 0 for all cores
	local cores = tonumber(b.env.NIX_BUILD_CORES) or 1
	b.njobs = if cores > 0 then cores else b.njobs
	local log = b.top / "jig.log"
	b.env.out = b.out.text
	b.env.JIG_LOG = log.text
	b.env.JIG_STORE_ROOTS = store_roots(b);

	(require :: any)("../" .. args[1])(b)

	if log:exists() then
		log_cache(b, log)
	end
	-- The sandbox's umask leaves files group-writable, and the daemon rejects such an output
	b.run { "chmod -R go-w ?", b.out }
end
