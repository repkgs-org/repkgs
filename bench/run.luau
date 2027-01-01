#!/usr/bin/env luau-host
--!strict
-- Times the slow parts of the builder on synthetic fixtures
local cli = require "../tools/cli"
local core = require "../builder/core"
local debug = require "../builder/debug"
local exports = require "../builder/exports"
local finish = require "../builder/finish"
local fixtures = require "./fixtures"
local lists = require "../builder/lists"
local strings = require "../builder/strings"
local types = require "../builder/types"

local w = strings.words

type Build = types.Build
type Path = types.Path
-- `before` is not timed. Steps that change a tree get a fresh copy there in each round
type Bench = { name: string, note: string, before: (() -> ())?, run: () -> () }

local function fresh(b: Build, from: Path): () -> ()
	return function()
		for _, dir in { b.out, b.dest, b.debug } do
			dir:remove()
		end
		b.run { "cp", "-a", from, b.out }
	end
end

-- A build whose last phase is done
local function finished(b: Build): Build
	local build: Build = table.clone(b :: any)
	build.env = table.clone(b.env)
	build.log = function() end
	build.src, build.build = b.top / "source", b.top / "build"
	build.out, build.debug = b.top / "prefix", b.top / "debug"
	build.dest = b.store / `{string.rep("q", 32)}-pkg`
	build.deps = exports.closure(b, fixtures.dep_store(b, b.store))
	build.roots, build.dependencies, build.build_dependencies = {}, {}, {}
	build.spec = {
		name = "pkg",
		version = "1",
		debug = true,
		prebuilt = false,
		phases = {},
		tests = { version = false },
	}
	local launch = b.store / `{string.rep("l", 32)}-launch/bin/launch`
	launch:write ""
	build.platform = {
		launch = launch,
		name = "x86_64-linux",
		os = "linux",
		binfmt = "elf",
		cross = false,
		emulator = {},
		ext = { shared = ".so", static = ".a", exe = "" },
	} :: any
	build.template = function(text)
		return exports.template(text, build.out, build.store)
	end
	return build
end

local function producers(b: Build): { Bench }
	local source = (b.top / "locks"):mkdir()
	local sum, locks = fixtures.go_sum(b, 900);
	(source / "Cargo.lock"):write(fixtures.cargo_lock(600));
	(source / "go.sum"):write(sum);
	(source / "uv.lock"):write(fixtures.uv_lock(300));
	(source / "pyproject.toml"):write '[project]\nname = "project"\nversion = "0"\n';
	(b.top / "go-locks.toml"):write(b.toml.encode(locks));
	(b.top / "sys-libs.json"):write "{}"
	local function none(name: string): string
		return `/nix/store/{string.rep("x", 32)}-{name}`
	end
	-- The environment that nix/fetch.nix gives the producers
	local env = {
		source = source.text,
		root = ".",
		lockFile = "",
		system = "x86_64-linux",
		cpu = "x86_64",
		pythonVersion = "3.13.1",
		extras = "",
		groups = "",
		sdist = "",
		git = "",
		environ = "{}",
		prefer = "wheel",
		seed = none "seed",
		jig = none "jig",
		luau = none "luau",
		sysLibs = `{b.top}/sys-libs.json`,
		locks = `{b.top}/go-locks.toml`,
	}
	local function produce(producer: string, note: string): Bench
		local main = b.builder / "fetch/main.luau"
		return {
			name = `producer/{producer}`,
			note = note,
			run = function()
				-- `run` would print its long log
				local r = b.try { "luau-host", main, producer, b.builder, env = env }
				if r.code ~= 0 then
					error(r.err, 0)
				end
			end,
		}
	end
	return {
		produce("cargo", "600 crates"),
		produce("go", "900 modules"),
		produce("pypi", "300 packages, a third of the dependencies with a marker"),
	}
end

local function benches(b: Build): { Bench }
	local source, installed = fixtures.source_tree(b.top / "fixture"), b.top / "installed"
	local build = finished(b)
	-- The links in the fixture are absolute, so it is created where the rounds use it
	fixtures.output(build, build.out)
	build.out:move(installed)
	local copied = fresh(build, installed)
	local count = `{#installed:files()} files, 60 links`
	local roots = lists.map(lists.slice(build.deps, 1, 8), function(d: types.Dep): Path
		return d.root
	end)
	local out: { Bench } = {
		{
			name = "prepare/fix-shebangs",
			note = "3000 files, 120 env scripts",
			before = fresh(build, source),
			run = function()
				core.fix_shebangs(build, build.out)
			end,
		},
		{
			name = "prepare/closure",
			note = "60 store paths from 8 roots",
			run = function()
				exports.closure(build, roots)
			end,
		},
		{
			name = "finish/split-debug",
			note = "120 ELF with DWARF",
			before = copied,
			run = function()
				debug.split(build)
			end,
		},
		{
			name = "finish/all",
			note = `{count}, the log of 20000 runs of jig`,
			before = function()
				copied()
				fixtures.jig_log(build.top / "jig.log")
			end,
			run = function()
				finish.build(build)
			end,
		},
	}
	return lists.concat(out, producers(build))
end

local function mean(values: { number }): number
	local sum = 0
	for _, v in values do
		sum += v
	end
	return sum / #values
end

local function measure(bench: Bench, rounds: number): { mean: number, std: number }
	local times: { number } = {}
	-- Round 0 is a warm-up
	for round = 0, rounds do
		if bench.before then
			bench.before()
		end
		local seconds = cli.elapsed(bench.run)
		if round > 0 then
			table.insert(times, seconds)
		end
	end
	local average = mean(times)
	local squares = lists.map(times, function(t: number): number
		return (t - average) ^ 2
	end)
	return { mean = average, std = math.sqrt(mean(squares)) }
end

local function report(b: Build, args: cli.Args, rounds: number)
	local old: { [string]: number } = {}
	if args.compare then
		for _, row in b.json.read(b.cwd / args.compare) do
			old[row.name :: string] = row.mean
		end
	end
	local chosen = lists.filter(benches(b), function(bench)
		return #args.rest == 0 or lists.any(args.rest, function(part)
			return strings.has(bench.name, part)
		end)
	end)
	local function ms(seconds: number): string
		return string.format("%.1f ms", seconds * 1000)
	end
	if #chosen == 0 then
		error(`no bench has {table.concat(args.rest, " or ")} in its name`, 0)
	end
	local results = lists.map(chosen, function(bench): any
		local r = measure(bench, rounds)
		b.log("", `  {bench.name}: {ms(r.mean)}`)
		return { name = bench.name, mean = r.mean, std = r.std, note = bench.note }
	end)
	local rows = lists.map(results, function(r): { [string]: any }
		local was = old[r.name] or 0
		local ratio = if was > 0 then string.format("%.2f", r.mean / was) else ""
		return {
			name = r.name,
			mean = ms(r.mean),
			std = ms(r.std),
			was = if was > 0 then ms(was) else "",
			ratio = ratio,
			note = r.note,
		}
	end)
	local fields = if args.compare then w "name mean std was ratio" else w "name mean std note"
	print(cli.table(rows, fields))
	if args.save then
		local records = lists.map(results, function(r)
			return b.json.record(r, w "name mean std note")
		end);
		(b.cwd / args.save):write(b.json.encode(records, 2))
	end
end

local function run(b: Build, args: cli.Args)
	local rounds = tonumber(args.rounds or "5")
	if not rounds or rounds < 1 then
		error("--rounds wants a number", 0)
	end
	local function built(given: string?, attr: string): string
		local bootstrap = b.builder.parent / "bootstrap"
		return given or b.output { "nix-build ? -A ? --no-out-link", bootstrap, attr }
	end
	local jig, seed = built(args.jig, "stage0.jig"), built(args.seed, "seed")
	b.top = b.path(b.output "mktemp -d -t bench.XXXXXX")
	b.store = (b.top / "store"):mkdir()
	-- The compiler comes from the seed. reloc-fixup is replaced because the real one only accepts paths in
	-- /nix/store
	local tools = (b.top / "bin"):mkdir();
	(tools / "jig"):link(`{jig}/bin/jig`);
	(tools / "reloc-fixup"):write "#!/bin/sh\n";
	(tools / "reloc-fixup"):make_executable()
	b.env.PATH = `{tools}:{seed}/bin:{b.env.PATH}`
	b.env.NIX_STORE = "/nix/store"
	b.env.NIX_BUILD_TOP = b.top.text
	b.env.TMPDIR = b.top.text
	b.env.JIG_NIX_STORE_OFFLINE = "1" -- do not talk to the nix daemon

	local ok, message = pcall(report, b, args, rounds)
	if args.keep then
		b.log("", `kept {b.top}`)
	else
		b.top:remove()
	end
	if not ok then
		error(message, 0)
	end
end

return function(raw: any, args: { string })
	cli.command(raw, args, "bench/run", {
		usage = "[NAME…] [--rounds N] [--save FILE] [--compare FILE] [--jig PATH] [--seed PATH] [--keep]",
		doc = "times the builder on synthetic fixtures. NAME: part of the name of a bench, default all. --save: results as "
			.. "JSON (seconds). --compare: the ratio against such a file. --jig, --seed: default built from bootstrap/. "
			.. "--keep: leave the fixtures",
		options = {
			rounds = "value",
			save = "value",
			compare = "value",
			jig = "value",
			seed = "value",
			keep = "flag",
		},
		run = run,
	})
end
