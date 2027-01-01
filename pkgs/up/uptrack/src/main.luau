#!/usr/bin/env luau-host
--!strict
-- Command line of uptrack, see docs/uptrack.md
local strings = require "../../../../builder/strings"
local cli = require "../../../../tools/cli"
local describe = require "./describe"
local lists = require "../../../../builder/lists"
local locks = require "./locks"
local nix = require "./nix"
local pipeline = require "./pipeline"
local plan = require "./plan"
local types = require "../../../../builder/types"

local w = strings.words

local insert = table.insert

type Build = types.Build
type Package = pipeline.Package

-- `all` includes packages without an upstream to poll (in-tree sources and frozen upstreams)
local function selected(b: Build, names: { string }, all: boolean?): { Package }
	local packages = lists.filter(pipeline.discover(b, nix.root(b)), function(p)
		return all == true or p.tracked
	end)
	local missing = lists.filter(names, function(name)
		return not lists.any(packages, function(p)
			return p.name == name
		end)
	end)
	if #missing > 0 then
		error(`no sources.toml for {table.concat(missing, ", ")}`, 0)
	end
	return if #names == 0
		then packages
		else lists.filter(packages, function(p)
			return table.find(names, p.name) ~= nil
		end)
end

local function planned(b: Build, names: { string }, prerelease: boolean?): { Package }
	return pipeline.decide(b, pipeline.resolve(b, selected(b, names)), prerelease)
end

local function pending(packages: { Package }): { Package }
	return lists.filter(packages, function(p)
		return p.to ~= nil
	end)
end

-- Logs the packages that could not be updated, and returns how many there are
local function report_problems(b: Build, packages: { Package }): number
	local problems = lists.filter(packages, function(p)
		return p.to == nil and p.note ~= nil
	end)
	if #problems > 0 then
		b.log("", cli.table(problems :: any, w "name from note") .. "\n")
	end
	return #problems
end

local commands: { [string]: cli.Command } = {}

commands.list = {
	usage = "[NAME…]",
	doc = "parse and validate every sources.toml",
	run = function(b: Build, args: cli.Args)
		local rows = lists.map(selected(b, args.rest), function(p: Package): { [string]: any }
			local hooks = table.concat(lists.keys(p.hook :: any), " ")
			return { name = p.name, purl = p.upstream.purl, version = p.pin.version, hooks = hooks }
		end)
		print(cli.table(rows, w "name purl version hooks"))
	end,
}

commands.check = {
	usage = "[NAME…] [--json] [--prerelease]",
	doc = "poll upstreams, print pending updates and problems, write nothing. Exits 10 when updates are pending",
	options = { json = "flag", prerelease = "flag" },
	run = function(b: Build, args: cli.Args): number
		local packages = planned(b, args.rest, args.prerelease)
		if args.json then
			print(plan.encode(b, packages))
			return 0
		end
		local updates = pending(packages)
		local problems = report_problems(b, packages)
		if #updates > 0 then
			b.log("", cli.table(updates :: any, w "name from to note") .. "\n")
		end
		b.log("", `{#packages} checked, {#updates} pending, {problems} problems`)
		return if #updates > 0 then 10 else 0
	end,
}

-- Creates one commit per update, titled `name: 1.2 -> 1.3`, so that a bad update can be reverted alone. Only
-- commits the package directory and locks/
local function commit(b: Build, e: Package)
	local root = nix.root(b)
	local paths = lists.filter({ e.dir:from(root), "locks" }, function(p: string): boolean
		return (root / p):exists()
	end)
	local lines = { `{e.name}: {if e.from then `{e.from} ->` else "new package at"} {e.to}`, "" }
	for _, s in e.sources or {} do
		-- Two sources can share a URL, one unpacked and one not
		if not table.find(lines, s.url) then
			insert(lines, s.url)
		end
	end
	if e.new_pin.date then
		insert(lines, `released {e.new_pin.date}`)
	end
	local message = table.concat(lines, "\n") .. "\n"
	if (root / ".jj"):exists() then
		b.run { "jj commit --quiet -m ? ?", message, paths, cwd = root }
	else
		b.run { "git add -A -- ?", paths, cwd = root }
		b.run { "git commit --quiet -m ? --only -- ?", message, paths, cwd = root }
	end
end

commands.apply = {
	usage = "[NAME…] [--plan FILE] [--prerelease] [--commit]",
	doc = "write hash and [pin] (+ files of hooks, locks) for pending updates. --plan: a saved `check --json` "
		.. "instead of asking upstreams. --commit: one commit per update (`name: from -> to`), jj or git. Exits 1 "
		.. "when a package could not be updated",
	options = { plan = "value", prerelease = "flag", commit = "flag" },
	run = function(b: Build, args: cli.Args): number
		local file: string? = args.plan
		local packages = if file then plan.decode(b, (b.cwd / file):read()) else planned(b, args.rest, args.prerelease)
		local updates = pending(packages)
		for _, e in updates do
			b.log("", `{e.name}: {e.from or "new"} → {e.to}`)
			pipeline.apply(b, e)
			locks.add(b, e)
			-- Updating the compiler invalidates every version set that was solved for it
			for _, eco in e.upstream.relocks or {} do
				for _, p in selected(b, {}, true) do
					if p.locks[eco] then
						b.log("", `  relock {p.name}`)
						locks.add(b, p)
					end
				end
			end
			if args.commit then
				commit(b, e)
			end
		end
		if #updates > 0 then
			print(cli.table(updates :: any, w "name from to"))
		end
		return if report_problems(b, packages) > 0 then 1 else 0
	end,
}

commands.describe = {
	usage = "[NAME…] [--base REV] [--group NAME] [--no-rebuilds]",
	doc = "pull request title (first line) and text for the updates in the working tree since REV, origin/main. "
		.. '--group: name of the batch, for more than one package, "batch". --no-rebuilds: do not count the changed '
		.. "derivations (two evaluations of nix/checks.nix)",
	options = { base = "value", group = "value", ["no-rebuilds"] = "flag" },
	run = function(b: Build, args: cli.Args)
		local base = args.base or "origin/main"
		local changed = describe.changed(b, selected(b, args.rest), base)
		if #changed == 0 then
			error(`no [pin] version differs from {base}`, 0)
		end
		local count = if args.no_rebuilds then nil else describe.rebuilds(b, base)
		local text = describe.render(b, changed, count, args.group or "batch")
		print(`{text.title}\n\n{text.body}`)
	end,
}

commands.verify = {
	usage = "[NAME…]",
	doc = "build packages at their current pin (after a manual edit, or to check again)",
	run = function(b: Build, args: cli.Args)
		local rows: { { [string]: any } } = {}
		for _, p in selected(b, args.rest) do
			local v = pipeline.verify(b, p)
			if v.log then
				b.log(p.name, v.log)
			end
			local closure = if v.closure then string.format("%.1f MiB", v.closure / 2 ^ 20) else ""
			local row: { [string]: any } =
				{ name = p.name, verified = v.verified, took = `{v.took}s`, closure = closure }
			insert(rows, row)
		end
		print(cli.table(rows, w "name verified took closure"))
		return if lists.any(rows, function(r)
				return not r.verified
			end)
			then 1
			else 0
	end,
}

commands.rehash = {
	usage = "[NAME…]",
	doc = "prefetch sources again at the current pin, e.g. after editing a url",
	run = function(b: Build, args: cli.Args)
		local failed = 0
		for _, p in selected(b, args.rest, true) do
			b.log("", p.name)
			local ok, message = pcall(pipeline.rehash, b, p)
			if not ok then
				b.log("", `  failed: {message}`)
				failed += 1
			end
		end
		return if failed > 0 then 1 else 0
	end,
}

commands.lock = {
	usage = "[NAME…] [--prune]",
	doc = "record dependency hashes in locks/<eco>.toml for packages with [locks], at their current pin. "
		.. "--prune: afterwards drop entries no package uses any more (looks at every package, ignores names)",
	options = { prune = "flag" },
	run = function(b: Build, args: cli.Args)
		local used: { locks.Used } = {}
		for _, p in selected(b, if args.prune then {} else args.rest, true) do
			if next(p.locks) then
				b.log("", p.name)
				used = lists.concat(used, locks.add(b, p))
			end
		end
		if args.prune then
			locks.prune(b, used)
		end
	end,
}

commands.normalize = {
	usage = "FILE…",
	doc = "rewrite locks/<eco>.toml in normal form (treefmt)",
	run = function(b: Build, args: cli.Args)
		for _, file in args.rest do
			locks.normalize(b, b.cwd / file)
		end
	end,
}

commands.init = {
	usage = "DIR PURL URL [--allow RANGE]",
	doc = "write a new sources.toml and pin it to the newest version upstream lists. URL has {version} {tag} "
		.. '{major} {minor}. --allow: a version range, e.g. "<3"',
	options = { allow = "value" },
	run = function(b: Build, args: cli.Args)
		local dir, purl, url = args.rest[1], args.rest[2], args.rest[3]
		if not (dir and purl and url) then
			error("init wants a directory, a purl and an url", 0)
		end
		local file = (b.cwd / dir):mkdir() / "sources.toml"
		if file:exists() then
			error(`{file} exists`, 0)
		end
		-- JSON strings are valid TOML strings
		local quoted = b.json.encode
		local allow = if args.allow then `allow = {quoted(args.allow)}\n` else ""
		local source = `[[source]]\nkey = "default"\nurl = {quoted(url)}\n`
		file:write(`[upstream]\npurl = {quoted(purl)}\n{allow}\n{source}`)
		local ok, message = pcall(function()
			local e = pipeline.decide(b, pipeline.resolve(b, { pipeline.package(b, file) }))[1]
			if not e.to then
				error(`{purl}: {e.note}`, 0)
			end
			pipeline.apply(b, e)
			b.log("", `{file}: {e.to}`)
		end)
		if not ok then
			file:remove()
			if #file.parent:children() == 0 then
				file.parent:remove()
			end
			error(message, 0)
		end
	end,
}

return function(raw: any, args: { string })
	cli.main(raw, args, {
		name = "uptrack",
		about = "Upstream tracking for package trees (docs/uptrack.md)",
		commands = commands,
		order = w "list check apply verify describe rehash lock init normalize",
	})
end
