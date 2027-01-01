--!strict
-- luau-host main.luau BUILDER [--from-tree TREE] [--phase NAME]… [--exec PROGRAM ARG…]: runs a whole build from
-- the derivation's attributes (nix/package.nix). BUILDER is the directory of this file.
-- --from-tree: run only the tests, in the tree kept by tests.separate
-- --phase: run only these phases
-- --exec: run PROGRAM instead of phases, with their environment and in the workdir of the last setup
-- `repkgs dev` uses --phase and --exec. They keep the tree and skip finish
local core = require "./core"
local finish = require "./finish"
local host = require "./host"
local strings = require "./strings"
local lists = require "./lists"
local prepare = require "./prepare"
local types = require "./types"

local insert = table.insert

type Build = types.Build
type Path = types.Path
type Phase = { name: string, test: boolean, run: () -> () }

-- Finds the function for "ninja.build" in ninja.luau next to package.nix. Hyphens in phase names become
-- underscores
local function of_module(b: Build, file: string, name: string, verb: string): () -> ()
	local module = b.load(b.path(file):read(), `{b.spec.name}, {name}.luau`, {})()
	local key = strings.gsub(verb, "-", "_")
	local run = assert(module[key], `phase {name}.{verb}: {name}.luau has no {key}`) :: (Build) -> ()
	return function()
		run(b)
	end
end

local function of_system(b: Build, system: core.System, name: string, verb: string): () -> ()
	local options = b.spec[name]
	local run = assert((system :: any)[verb], `phase {name}.{verb}: {name} has no {verb}`) :: core.Phase
	return function()
		b.cwd = core.workdir(b, system, options)
		-- Changes to b.env only last for this phase
		local before = b.env
		b.env = table.clone(before)
		run(b, options)
		b.env = before
	end
end

-- Looks up and compiles all phases before the first one runs, so that mistakes show early
local function parse(b: Build, systems: { [string]: core.System }, modules: any): { Phase }
	-- Inline phases run in the workdir of the first build system
	local first = (b.spec.uses or {})[1]
	return lists.map(b.spec.phases, function(phase: any): Phase
		if type(phase) == "table" then
			local run = core.inline(b, `phase {phase.name}`, phase.run)
			return {
				name = phase.name,
				test = phase.name == "test",
				run = function()
					b.cwd = if first then core.workdir(b, systems[first], b.spec[first]) else b.src
					run()
				end,
			}
		end
		local name, verb = phase:match "^([^.]+)%.(.+)$"
		assert(name and verb, `phase '{phase}' is not <build system or module>.<phase>`)
		local run = if systems[name]
			then of_system(b, systems[name], name, verb)
			else of_module(b, assert(modules[name], `phase {phase}: no module {name}`), name, verb)
		return { name = phase, test = verb == "test", run = run }
	end)
end

type Options = { tree: string?, phases: { string }, exec: { string }? }

local function options(args: { string }): Options
	local tree: string? = nil
	local phases: { string } = {}
	for i = 1, #args, 2 do
		if args[i] == "--exec" then
			return { tree = tree, phases = phases, exec = lists.slice(args, i + 1) }
		end
		local value = assert(args[i + 1], `{args[i]} wants a value`)
		if args[i] == "--from-tree" then
			tree = value
		elseif args[i] == "--phase" then
			insert(phases, value)
		else
			error(`main.luau: unknown argument {args[i]}`, 0)
		end
	end
	return { tree = tree, phases = phases }
end

-- Changes that phases made to b.env. `repkgs dev` runs each phase in its own process, which reads them back.
-- null marks a removed variable
local function saved_env(b: Build): Path
	return b.top / "phase-env.json"
end

local function load_env(b: Build)
	local file = saved_env(b)
	if file:exists() then
		for _, pair in b.json.pairs(b.json.read(file)) do
			b.env[pair[1]] = pair[2]
		end
	end
end

local function save_env(b: Build, before: { [string]: string })
	local file = saved_env(b)
	local changes = if file:exists() then b.json.pairs(b.json.read(file)) else {}
	for name, value in b.env do
		if before[name] ~= value then
			insert(changes, { name, value } :: { any })
		end
	end
	for name in before do
		if b.env[name] == nil then
			insert(changes, { name } :: { any })
		end
	end
	file:write(b.json.encode(b.json.object(changes)))
end

return function(raw: any, args: { string })
	local b = host(raw) :: any
	b.builder = b.path(assert(args[1], "main.luau: no BUILDER"))
	local given = options(lists.slice(args, 2))
	local keep = #given.phases > 0 or given.exec ~= nil
	local a = b.json.read(b.env.NIX_ATTRS_JSON_FILE)
	b.seed = b.path(a.seed) / "bin"

	local uses: { string } = a.spec.uses or {}
	local systems: { [string]: core.System } = {}
	for _, name in uses do
		systems[name] = (require :: any)(`./systems/{name}`)
	end
	prepare(b, a, systems, { tree = given.tree, keep = keep })
	local phases = parse(b, systems, a.modules or {})
	for _, name in given.phases do
		local names = lists.map(phases, function(phase): string
			return phase.name
		end)
		assert(table.find(names, name), `no phase {name}, have: {table.concat(names, " ")}`)
	end

	for _, name in uses do
		b.log("setup", name)
		local system = systems[name]
		b.cwd = core.workdir(b, system, b.spec[name]):mkdir()
		if system.setup then
			system.setup(b, b.spec[name])
		end
	end
	-- Phases from package modules start in the workdir of the last setup
	local after_setup = b.cwd
	if keep then
		load_env(b)
	end
	if given.exec then
		b.exec { given.exec }
	end
	local before = table.clone(b.env)

	local tests = b.spec.tests or {}
	for _, phase in phases do
		local wanted
		if #given.phases > 0 then
			wanted = table.find(given.phases, phase.name) ~= nil
		elseif given.tree then
			wanted = phase.test
		else
			wanted = not phase.test or (b.tests_run and not tests.separate)
		end
		if wanted then
			b.log("phase", phase.name)
			b.cwd = after_setup
			phase.run()
		end
	end

	if keep then
		save_env(b, before)
	elseif given.tree then
		finish.tests(b)
	else
		finish.build(b, if tests.separate then b.path(a.outputs.tree) else nil)
	end
end
