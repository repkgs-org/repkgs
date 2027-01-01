--!strict
-- What the subcommands share: the root of the set, how to call nix, and the cache socket
local lists = require "../../builder/lists"
local strings = require "../../builder/strings"
local types = require "../../builder/types"

type Build = types.Build
type Path = types.Path

local nix = {}

-- Where a build sees the cache socket
local INSIDE = "/nix/var/nix/jigd/socket"

-- Passed explicitly so that nix.conf does not matter
nix.FEATURES = { "--extra-experimental-features", "nix-command ca-derivations dynamic-derivations" }

function nix.root(b: Build): Path
	return b.builder.parent
end

-- Turns the value of --for into arguments of nix-build
function nix.platform_args(platform: string?): { string }
	return lists.when(platform, "--argstr", "platform", platform)
end

-- Every expression can use `set`, `package`, and the strings in `args`
local PRELUDE = [[
set = import root (if platform == "" then { } else { inherit platform; });
  # a typo names its neighbours instead of the trace of nix
  package = attr: set.${attr} or (throw "no package ${attr}, near: ${toString (
    builtins.filter (a: builtins.substring 0 2 a == builtins.substring 0 2 attr) (builtins.attrNames set)
  )}");
]]

-- Evaluates one expression. Errors show only the last `error:` line of nix, not the trace through our
-- expression
function nix.eval(b: Build, expr: string, platform: string?, args: { [string]: string }?): any
	local names, given = { "root", "platform" }, {} :: { string }
	for name, value in args or {} do
		table.insert(names, name)
		given = lists.concat(given, { "--argstr", name, value })
	end
	local r = b.try {
		"nix-instantiate",
		nix.FEATURES,
		-- The path of a dynamic derivation is only known after its .drv is written
		{ "--eval", "--read-write-mode", "--strict", "--json" },
		{ "--expr", `\{ {table.concat(names, ", ")} }: let {PRELUDE} in {expr}` },
		{ "--arg", "root", nix.root(b), "--argstr", "platform", platform or "" },
		given,
	}
	if r.code ~= 0 then
		local message = r.err
		for line in r.err:gmatch "[^\n]+" do
			message = line:match "^%s*error:%s*(.*)$" or message
		end
		error(message, 0)
	end
	return b.json.decode(r.out)
end

function nix.drv(b: Build, attr: string, platform: string?): string
	return nix.eval(b, "(package attr).drvPath", platform, { attr = attr })
end

-- A crashed jigd leaves its socket file behind, so this checks that something listens
function nix.is_socket(b: Build, p: Path): boolean
	return p:exists() and strings.has(b.path("/proc/net/unix"):read(), ` {p:real()}\n`)
end

-- In /tmp instead of XDG_RUNTIME_DIR, because the build user of nix must reach it (extra-sandbox-paths)
function nix.jigd_dir(b: Build): Path
	return b.path(`/tmp/jigd-{b.output { "id", "-u" }}`)
end

function nix.jigd_socket(b: Build): Path?
	local places = { INSIDE, (nix.jigd_dir(b) / "socket").text }
	if b.env.JIG_SOCK then
		table.insert(places, 1, (b.cwd / b.env.JIG_SOCK).text)
	end
	for _, place in places do
		if nix.is_socket(b, b.path(place)) then
			return b.path(place)
		end
	end
	return nil
end

-- Maps the socket into the sandbox, which only a trusted user may do. Builds stay local because remote builders
-- have no cache
function nix.cache_args(b: Build): { string }
	local socket = nix.jigd_socket(b)
	if not socket then
		b.log("repkgs", "no jigd socket, building uncached (repkgs cache start)")
		return {}
	end
	return { "--option", "extra-sandbox-paths", `{INSIDE}={socket}`, "--builders", "" }
end

return nix
