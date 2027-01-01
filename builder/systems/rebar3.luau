--!strict
-- Runs rebar3 with the locked Hex packages in _checkouts/, which rebar3 prefers over the lock and uses without
-- asking a registry
local beam = require "../beam"
local build_cache = require "../build_cache"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

type Build = types.Build
type Options = { root: string, deps: string, flags: { string } }

local rebar3 = {}

rebar3.options = {
	flags = { default = {}, doc = "extra arguments for rebar3 compile" },
}

local COMPILED = "_build/default/checkouts"

local function cache_key(b: Build, o: Options): string
	-- rebar.config can override how dependencies compile
	local config = b.cwd:glob "rebar.config{,.script}"
	local args = lists.concat({ b.env.ERL_COMPILER_OPTIONS }, o.flags)
	return build_cache.key(b, `rebar3-deps/{b.path(o.deps).name}`, config, args)
end

function rebar3.setup(b: Build, o: Options)
	b.env.HOME = b.build.text
	b.env.REBAR_CACHE_DIR = `{b.build}/rebar3-cache`
	b.env.REBAR_OFFLINE = "1"
	b.env.ERL_AFLAGS = "+B"
	b.env.LANG = "C.UTF-8"
	b.env.ERL_COMPILER_OPTIONS = "deterministic"
	for _, tar in b.path(o.deps):glob "packages/hexpm/*.tar" do
		-- Files are named <name>-<version>.tar. Hex names have no hyphens, but versions may (2.0.0-rc.2)
		beam.unpack(b, tar, b.cwd / "_checkouts" / strings.gsub(tar.name, "%-%d.*$", ""))
	end
	local restored = build_cache.restore_dir(b, cache_key(b, o), b.cwd / COMPILED)
	b.log("rebar3-deps", if restored then "restored" else "cold")
end

function rebar3.build(b: Build, o: Options)
	b.run { "rebar3 compile ?", o.flags }
	build_cache.store_dir(b, cache_key(b, o), b.cwd / COMPILED)
end

-- Not in the default phases, because rebar.lock does not include dependencies of the test profile
function rebar3.test(b: Build)
	b.run "rebar3 eunit"
end

function rebar3.install(b: Build)
	b.run "rebar3 escriptize"
	for _, f in b.cwd:glob "_build/default/bin/*" do
		beam.install_escript(b, f)
	end
end

return rebar3
