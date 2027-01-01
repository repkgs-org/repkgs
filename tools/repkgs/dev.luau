--!strict
-- Runs the builder of a derivation with its own attributes in a directory that stays, so there is no second
-- description of a build. `--exec` ends in a shell, `--phase` runs one phase (builder/main.luau).
-- The .drv has placeholders instead of the paths of content-addressed inputs. nix-shell cannot replace them,
-- `resolve` does, computing them as Nix does
local cli = require "../cli"
local lists = require "../../builder/lists"
local nix = require "./nix"
local strings = require "../../builder/strings"
local types = require "../../builder/types"

local insert = table.insert

type Build = types.Build
type Path = types.Path

local dev = {}

-- The inputs as arguments of `nix build`: "<drv>^out,lib", or "<drv>^out^out" for a dynamic derivation
local function installables(b: Build, inputs: any): { string }
	local out: { string } = {}
	for name, want in inputs.drvs do
		-- Newer versions of Nix print only the name within the store
		local drv = b.path "/nix/store" / name
		if #want.outputs > 0 then
			insert(out, `{drv}^{table.concat(want.outputs, ",")}`)
		end
		for output, dynamic in want.dynamicOutputs do
			insert(out, `{drv}^{output}^{table.concat(dynamic.outputs, ",")}`)
		end
	end
	return out
end

-- The placeholder of an output is "/" + nix32(sha256("nix-upstream-output:<drv hash>:<name>[-<out>]"))
local PLACEHOLDERS = [[
map (s: "/" + builtins.convertHash {
  hash = builtins.hashString "sha256" s;
  hashAlgo = "sha256";
  toHashFormat = "nix32";
}) (builtins.fromJSON names)
]]

local function placeholders(text: string): { string }
	local out: { string } = {}
	for word in text:gmatch "/(%w+)" do
		if #word == 52 and not word:find "[eotuA-Z]" then
			insert(out, "/" .. word)
		end
	end
	return lists.unique(out)
end

-- Replaces the placeholders in `text` with the output paths printed by `nix build --json`
function dev.resolve(b: Build, built: any, text: string): string
	local names, paths = {} :: { string }, {} :: { string }
	local dynamic: { string } = {}
	for _, entry in built do
		for output, path in entry.outputs do
			if type(entry.drvPath) ~= "string" then
				insert(dynamic, path)
				continue
			end
			local hash, name = string.match(b.path(entry.drvPath).name, "^(%w+)%-(.*)%.drv$")
			assert(hash, `{entry.drvPath} is no .drv`)
			local suffix = if output == "out" then "" else `-{output}`
			insert(names, `nix-upstream-output:{hash}:{name}{suffix}`)
			insert(paths, path)
		end
	end
	for i, placeholder in nix.eval(b, PLACEHOLDERS, nil, { names = b.json.encode(names) }) do
		text = strings.replace(text, placeholder, paths[i])
	end
	-- The placeholder that is left belongs to the dynamic derivation. With two of them it is unclear which is
	-- which
	local left = placeholders(text)
	if #left ~= #dynamic or #left > 1 then
		error(`{#left} placeholders for {#dynamic} dynamic inputs: {table.concat(left, " ")}`, 0)
	end
	return if left[1] then strings.replace(text, left[1], dynamic[1]) else text
end

local function quoted(text: types.Text): string
	return `'{strings.replace(tostring(text), "'", "'\\''")}'`
end

local function phase_names(attrs: any): { string }
	return lists.map(attrs.spec.phases, function(phase: any): string
		return if type(phase) == "table" then phase.name else phase
	end)
end

-- Imitates the sandbox in `top`: .attrs.json with the outputs under outputs/, `run` to start the builder in its
-- environment, and `rc` for the shell
function dev.write_tree(b: Build, top: Path, v: { attrs: any, builder: string, args: { string } }, outputs: { string })
	local paths = lists.map(outputs, function(o): { any }
		return { o, `{top}/outputs/{o}` }
	end)
	local attrs = lists.concat(b.json.pairs(v.attrs), { { "outputs", b.json.object(paths) } :: { any } });
	(top / ".attrs.json"):write(b.json.encode(b.json.object(attrs)))

	local run = top / "run"
	run:write(table.concat({
		"#!/bin/sh",
		'exec env -i REPKGS_TERM="${TERM:-dumb}" ${JIG_SOCK:+JIG_SOCK="$JIG_SOCK"} NIX_STORE=/nix/store \\',
		`  NIX_BUILD_TOP={quoted(top)} NIX_ATTRS_JSON_FILE={quoted(top / ".attrs.json")} \\`,
		`  {table.concat(lists.map(lists.concat({ v.builder }, v.args), quoted), " ")} "$@"`,
		"",
	}, "\n"))
	run:make_executable();
	(top / "rc"):write(table.concat({
		`phases() \{ printf '%s\\n' {table.concat(lists.map(phase_names(v.attrs), quoted), " ")}; }`,
		`phase() \{ {quoted(run)} --phase "$1"; }`,
		"case $- in *i*)",
		"  TERM=$REPKGS_TERM", -- the build itself uses a dumb one
		`  PS1={quoted(`{v.attrs.name} \\w> `)}`,
		'  echo "repkgs dev: $PWD. \\`phases\\` lists them, \\`phase <name>\\` runs one"',
		"esac",
		"",
	}, "\n"))
end

-- Does nothing if the tree already belongs to this .drv
local function prepare_tree(b: Build, drv: string, top: Path)
	local stamp = top / "drv"
	if stamp:exists() and stamp:read() == drv then
		return
	end
	local shown = b.json.decode(b.output { "nix ? derivation show ?", nix.FEATURES, drv })
	local v = b.json.pairs(shown.derivations)[1][2]
	local inputs = installables(b, v.inputs)
	local built =
		b.json.decode(b.output { "nix ? build --no-link --json ? ?", nix.FEATURES, nix.cache_args(b), inputs })
	-- The builder is content-addressed too, so its path needs resolving as well
	local text = b.json.encode(b.json.object({
		{ "attrs", v.structuredAttrs },
		{ "builder", v.builder },
		{ "args", v.args },
	} :: { { any } }))
	dev.write_tree(b, top, b.json.decode(dev.resolve(b, built, text)), lists.keys(v.outputs))
	stamp:write(drv)
end

dev.command = {
	usage = "[--for PLATFORM] [--fresh] [--reset] ATTR [COMMAND…]",
	doc = "the package's build by hand in a tree that stays (tools/repkgs/README.md): a shell, or COMMAND in it. "
		.. "--fresh: remove the tree first. --reset: unpack and patch the source again, keep the rest",
	options = { ["for"] = "value", fresh = "flag", reset = "flag" },
	run = function(b: Build, args: cli.Args)
		local attr, platform = args.rest[1], args["for"]
		if not attr then
			error("repkgs dev <attr>", 0)
		end
		local cache = b.env.XDG_CACHE_HOME or `{b.env.HOME}/.cache`
		local top = b.path(cache) / `repkgs/dev/{attr}-{platform or "native"}`
		if args.fresh then
			top:remove()
		elseif args.reset then
			for _, name in { "source", "build", "outputs", "phase-env.json" } do
				(top / name):remove()
			end
		end
		top:mkdir()
		-- A root for the .drv. With keep-outputs it also keeps the inputs as long as the tree exists
		local root = { "--add-root", `{top}/drv-root`, "--indirect" }
		b.output { "nix-instantiate", nix.root(b), "-A", attr, root, nix.FEATURES, nix.platform_args(platform) }
		prepare_tree(b, (top / "drv-root"):real().text, top)

		local socket = nix.jigd_socket(b)
		b.env.JIG_SOCK = if socket then socket.text else nil
		local bash, rc = b.tool "bash", top / "rc"
		local commands = table.concat(args.rest, " ", 2)
		local shell = if commands == ""
			then { bash, "--noprofile", "--rcfile", rc, "-i" }
			else { bash, "-c", `. {quoted(rc)}\n{commands}` }
		b.exec { top / "run", "--exec", shell }
	end,
} :: cli.Command

return dev
