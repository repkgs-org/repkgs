#!/usr/bin/env luau-host
--!strict
-- The entry point for working on the set. The subcommands are thin wrappers around nix-build, nix, uptrack, jigd
-- and treefmt
local cli = require "../cli"
local dev = require "./dev"
local lists = require "../../builder/lists"
local nix = require "./nix"
local options = require "./options"
local strings = require "../../builder/strings"
local types = require "../../builder/types"
local upload = require "./upload"

local w = strings.words

type Build = types.Build
type Path = types.Path

local commands: { [string]: cli.Command } = {}

local function wanted(args: cli.Args, usage: string): string
	return args.rest[1] or error(`repkgs {usage}`, 0)
end

local PACKAGE = [[
{
  package,
  pkgs,
}:
package {
  name = "NAME";
  uses = [ "autotools" ];
}
]]

-- Replaces this process, for the progress bar and exit code of nix
local function build(b: Build, file: Path, attrs: { string }, platform: string?)
	local selected: { string } = {}
	for _, attr in attrs do
		selected = lists.concat(selected, { "-A", attr })
	end
	local how = w "--no-out-link --log-format bar-with-logs"
	b.exec { "nix-build", file, nix.FEATURES, how, nix.cache_args(b), nix.platform_args(platform), selected }
end

commands.build = {
	usage = "[--for PLATFORM] ATTR…",
	doc = "build packages through the compile cache",
	options = { ["for"] = "value" },
	run = function(b: Build, args: cli.Args)
		wanted(args, "build <attr>…, or nix-build nix/checks.nix for the whole set")
		build(b, nix.root(b), args.rest, args["for"])
	end,
}

commands.test = {
	usage = "[--for PLATFORM] [ATTR…]",
	doc = "build <pkg>.tests (tests.separate packages), or the package itself when it tests in-build. Without ATTR: "
		.. "the builder's own tests (tests/builder), run those after editing builder/",
	options = { ["for"] = "value" },
	run = function(b: Build, args: cli.Args)
		local platform: string? = args["for"]
		if #args.rest == 0 then
			build(b, nix.root(b) / "tests/builder", {}, platform)
			return
		end
		local targets = lists.map(args.rest, function(attr): string
			local separate = nix.eval(b, "package attr ? tests", platform, { attr = attr })
			return if separate then `{attr}.tests` else attr
		end)
		build(b, nix.root(b), targets, platform)
	end,
}

commands.log = {
	usage = "[--for PLATFORM] ATTR",
	doc = "the build log of a package's derivation",
	options = { ["for"] = "value" },
	run = function(b: Build, args: cli.Args)
		local drv = nix.drv(b, wanted(args, "log <attr>"), args["for"])
		local r = b.try { "nix", nix.FEATURES, "log", drv }
		if r.code ~= 0 then
			error(`no local log for {drv}: built elsewhere or substituted, \`repkgs build\` it here first`, 0)
		end
		print(r.out)
	end,
}

commands.list = {
	usage = "[--for PLATFORM] [--unsupported] [--json]",
	doc = "packages a platform supports, or the ones it does not and why",
	options = { ["for"] = "value", unsupported = "flag", json = "flag" },
	run = function(b: Build, args: cli.Args)
		local names = "(builtins.attrNames set)"
		local expr = if args.unsupported
			then `map (name: \{ inherit name; reason = set.$\{name}.unsupportedReason; }) (builtins.filter (n: !set.$\{n}.supported) {names})`
			else `builtins.filter (n: set.$\{n}.supported) {names}`
		local rows = nix.eval(b, expr, args["for"])
		if args.json then
			print(b.json.encode(rows, 2))
		elseif args.unsupported then
			print(cli.table(rows, { "name", "reason" }))
		else
			print(table.concat(rows, "\n"))
		end
	end,
}

local INFO = [[
let p = package attr; in {
  name = p.pname;
  version = p.version or null;
  inherit (p) platform supported;
  reason = p.unsupportedReason;
  uses = p.args.uses or [ ];
  features = builtins.mapAttrs (n: d: d // { value = p.features.${n}; }) (p.args.features or { });
}
]]

commands.info = {
	usage = "[--for PLATFORM] [--json] ATTR",
	doc = "version, platform support, build systems and features of one package without building it",
	options = { ["for"] = "value", json = "flag" },
	run = function(b: Build, args: cli.Args)
		local p = nix.eval(b, INFO, args["for"], { attr = wanted(args, "info <attr>") })
		if args.json then
			print(b.json.encode(p, 2))
			return
		end
		print(`name      {p.name}`)
		print(`version   {p.version or ""}`)
		print(`platform  {p.platform}`)
		print(`uses      {table.concat(p.uses, " ")}`)
		if not p.supported then
			print(`unsupported  {p.reason}`)
		end
		local features: { { [string]: any } } = {}
		for name, f in p.features do
			local values = lists.map(f.values or {}, tostring)
			local value, choice = b.json.encode(f.value), table.concat(values, " | ")
			local row: { [string]: any } = { feature = name, value = value, values = choice, doc = f.doc }
			table.insert(features, row)
		end
		if #features > 0 then
			print("\n" .. cli.table(features, w "feature value values doc"))
		end
	end,
}

commands.options = options
commands.dev = dev.command

local function uptrack(b: Build): Path
	return nix.root(b) / "pkgs/up/uptrack/src/uptrack"
end

commands.new = {
	usage = "NAME PURL URL",
	doc = "a new package directory with sources.toml (uptrack init). PURL: pkg:github/owner/repo, pkg:pypi/name, "
		.. "pkg:gnu/name, …. URL: of the source, with {version} {tag} {major} {minor}",
	run = function(b: Build, args: cli.Args)
		local name, purl, url = args.rest[1], args.rest[2], args.rest[3]
		if not (name and purl and url) then
			error("repkgs new <name> <purl> <url>", 0)
		end
		local dir = nix.root(b) / `pkgs/{name:sub(1, 2)}/{name}`
		if dir:exists() then
			error(`{dir} exists`, 0)
		end
		local r = b.try { uptrack(b), "init", dir, purl, url }
		if r.code ~= 0 then
			dir:remove()
			error(`{r.err}uptrack init failed for {purl}, nothing written`, 0)
		end
		local file = dir / "package.nix"
		if not file:exists() then
			file:write(strings.replace(PACKAGE, "NAME", name))
		end
		b.log("", `{dir}: edit package.nix, then repkgs build {name}`)
	end,
}

commands.update = {
	usage = "COMMAND…",
	doc = "versions and lock tables: uptrack check | apply | lock | verify | rehash | list",
	raw = true,
	run = function(b: Build, args: cli.Args)
		b.exec { uptrack(b), args.rest }
	end,
}

commands.repro = {
	usage = "[--for PLATFORM] [ATTR…]",
	doc = "rebuild and compare against the store (nix-build --check). Default: zlib xz pcre2 jq sqlite ncurses",
	options = { ["for"] = "value" },
	run = function(b: Build, args: cli.Args)
		local attrs = if #args.rest > 0 then args.rest else w "zlib xz pcre2 jq sqlite ncurses"
		local platform = nix.platform_args(args["for"])
		local function status(attr: string): string
			local call = { nix.root(b), "-A", attr, "--no-out-link" }
			if b.try({ "nix-build", call, nix.FEATURES, nix.cache_args(b), platform }).code ~= 0 then
				return "build-failed"
			end
			-- Without the cache, because --check has to compile for real
			local r = b.try { "nix-build", call, nix.FEATURES, "--check", "--keep-failed", platform }
			local differs = strings.has(r.err, "may not be deterministic") or strings.has(r.err, "differs")
			return if r.code == 0 then "reproducible" elseif differs then "DIFFERS" else "check-failed"
		end
		local bad = false
		local rows = lists.map(attrs, function(attr): { [string]: any }
			local s = status(attr)
			bad = bad or s ~= "reproducible"
			return { attr = attr, status = s }
		end)
		print(cli.table(rows, { "attr", "status" }))
		return if bad then 1 else 0
	end,
}

local cache: { [string]: (b: Build, dir: Path, size: string) -> () } = {}

function cache.start(b: Build, dir: Path, size: string)
	local socket = dir / "socket"
	if nix.is_socket(b, socket) then
		b.log("", `jigd already serving {socket}`)
		return
	end
	dir:mkdir()
	socket:remove()
	local jigd = b.output { "nix-build ? ? -A jigd --no-out-link", nix.root(b), nix.FEATURES }
	local script = 'JIGD_SIZE=$1 setsid "$2/bin/jigd" "$3" > "$4" 2>&1 & echo $!'
	local pid = b.output { "sh", "-c", script, "sh", size, jigd, socket, dir / "log" };
	(dir / "pid"):write(pid)
	b.log("", `jigd pid {pid}, socket {socket}, log {dir}/log`)
end

function cache.stop(b: Build, dir: Path)
	local pid = dir / "pid"
	if pid:exists() then
		b.run { "kill", strings.words(pid:read()) }
		pid:remove();
		(dir / "socket"):remove()
	end
end

function cache.status(b: Build, dir: Path)
	local socket = nix.jigd_socket(b)
	print(`jigd: {socket or "not running"}`)
	if socket and (dir / "log"):exists() then
		print(b.output { "tail -n 3 ?", dir / "log" })
	end
end

commands.cache = {
	usage = "start|stop|status [--size GIB]",
	doc = "the compile cache daemon. --size: GiB before whole packs are evicted, default 50",
	options = { size = "value" },
	run = function(b: Build, args: cli.Args)
		local action = cache[args.rest[1] or ""] or error("repkgs cache start|stop|status", 0)
		action(b, nix.jigd_dir(b), args.size or "50")
	end,
}

commands.seed = upload.seed
commands.bootstrap = upload.bootstrap

commands.fmt = {
	usage = "[ARG…]",
	doc = "format and lint the tree (treefmt)",
	raw = true,
	run = function(b: Build, args: cli.Args)
		b.exec { "treefmt", args.rest, cwd = nix.root(b) }
	end,
}

return function(raw: any, args: { string })
	cli.main(raw, args, {
		name = "repkgs",
		about = "Working on the package set (tools/repkgs/README.md)",
		commands = commands,
		order = strings.words "build test log dev info list options new update repro cache fmt seed bootstrap",
	})
end
