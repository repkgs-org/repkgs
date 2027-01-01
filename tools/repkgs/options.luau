--!strict
-- Prints the options that each build system accepts, from `options` in builder/systems/<name>.luau
local cli = require "../cli"
local strings = require "../../builder/strings"
local lists = require "../../builder/lists"
local types = require "../../builder/types"

type Build = types.Build
type Option = { default: any, type: string?, nullable: boolean?, doc: string }

local COMMON = "every system also takes `root` (directory below the source), those with a tool `tool` (the package "
	.. "providing it) and those with lock files `deps` (the fetched dependencies, by default from the package's own "
	.. "lock file)"

local function type_of(o: Option): string
	local names = { boolean = "bool", table = "list", number = "int" }
	return o.type or names[type(o.default)] or type(o.default)
end

local function default_of(b: Build, o: Option): string
	return if o.type == "record" and next(o.default) == nil then "{}" else b.json.encode(o.default)
end

local function markdown(rows: { { string } }): string
	local aligned = cli.align(rows)
	local rule = lists.map(aligned[1], function(cell: string): string
		return string.rep("-", #cell)
	end)
	table.insert(aligned, 2, rule)
	local lines = lists.map(aligned, function(cells): string
		return `| {table.concat(cells, " | ")} |`
	end)
	return table.concat(lines, "\n")
end

return {
	usage = "[--json] [SYSTEM…]",
	doc = "the options every build system accepts (<name>.* in a package.nix), default all systems",
	options = { json = "flag" },
	run = function(b: Build, args: cli.Args)
		local have = lists.map((b.builder / "systems"):glob "*.luau", function(f): string
			return strings.cut_end(f.name, ".luau")
		end)
		local names = if #args.rest > 0 then lists.unique(args.rest) else have
		local unknown = lists.without(names, have)
		if #unknown > 0 then
			error(`no build system '{table.concat(unknown, " ")}', have: {table.concat(have, " ")}`, 0)
		end
		local all = lists.map(names, function(name): { any }
			return { name, (require :: any)(`../../builder/systems/{name}`).options }
		end)
		if args.json then
			local systems = lists.map(all, function(system): { any }
				local options = lists.map(lists.keys(system[2]), function(name): { any }
					local o: Option = system[2][name]
					local default = if default_of(b, o) == "{}" then b.json.object {} else o.default
					return {
						name,
						b.json.object(
							{ { "default", default }, { "doc", o.doc }, { "type", type_of(o) } } :: { { any } }
						),
					}
				end)
				return { system[1], b.json.object(options) }
			end)
			print(b.json.encode(b.json.object(systems), 2))
			return
		end
		print(COMMON .. "\n")
		for _, system in all do
			local rows = { { "option", "type", "default", "meaning" } }
			for _, name in lists.keys(system[2]) do
				local o: Option = system[2][name]
				table.insert(rows, { `\`{system[1]}.{name}\``, type_of(o), default_of(b, o), o.doc })
			end
			print(`## {system[1]}\n\n{markdown(rows)}\n`)
		end
	end,
} :: cli.Command
