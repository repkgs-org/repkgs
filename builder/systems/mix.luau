--!strict
-- Runs mix with MIX_ENV=prod. `mix deps.get` would need registry entries even offline, so we unpack deps/
-- ourselves and write the .hex manifest ("name,version,inner,repo") that Hex.SCM.lock_status checks
local beam = require "../beam"
local build_cache = require "../build_cache"
local core = require "../core"
local types = require "../types"

type Build = types.Build
type Options = { root: string, deps: string, escript: { string }, flags: { string } }

local mix = {}

mix.options = {
	escript = {
		default = {},
		doc = "escripts `mix escript.build` writes, installed into bin/. Empty: a mix release",
	},
	flags = { default = {}, doc = "extra arguments for mix compile" },
}

function mix.setup(b: Build, o: Options)
	local env = b.env
	local rebar3 = b.which "rebar3"
	env.MIX_ENV = "prod"
	env.MIX_HOME = `{b.build}/mix-home`
	env.MIX_ARCHIVES = `{core.tool_root(b, "hex")}/lib/archives`
	env.MIX_REBAR3 = if rebar3 then rebar3.text else ""
	env.MIX_OS_DEPS_COMPILE_PARTITION_COUNT = tostring(b.njobs)
	env.HEX_HOME = `{b.build}/hex-home`
	env.HEX_OFFLINE = "1"
	env.ERL_AFLAGS = "+B"
	env.LANG = "C.UTF-8"
	env.ERL_COMPILER_OPTIONS = "deterministic" -- keeps absolute paths and times out of .beam files
	-- Matches `"app": {:hex, :package, "version", "inner", …}`
	local entry = '"([%w_]+)": {:hex, :([%w_]+), "([^"]+)", "([0-9a-f]+)"'
	for app, name, version, inner in string.gmatch((b.cwd / "mix.lock"):read(), entry) do
		if #inner == 64 then
			local dest = b.cwd / "deps" / app
			beam.unpack(b, b.path(o.deps) / `packages/hexpm/{name}-{version}.tar`, dest);
			(dest / ".hex"):write(`{name},{version},{inner},hexpm`)
		end
	end
	local compiled = b.cwd / "_build/prod/lib"
	-- Dependencies read config/ while they compile, and mix.exs can pass them options
	local config = b.cwd:glob "{mix.exs,config/**}"
	local key = build_cache.key(b, `mix-deps/{b.path(o.deps).name}`, config, { env.ERL_COMPILER_OPTIONS })
	b.log("mix-deps", if build_cache.restore_dir(b, key, compiled) then "restored" else "cold")
	b.run "mix deps.compile --skip-umbrella-children"
	build_cache.store_dir(b, key, compiled)
end

function mix.build(b: Build, o: Options)
	b.run { "mix compile --no-deps-check ?", o.flags }
end

-- Not in the default phases, because dependencies for tests are usually not fetched
function mix.test(b: Build)
	b.run "mix test --no-deps-check"
end

function mix.install(b: Build, o: Options)
	if #o.escript > 0 then
		b.run "mix escript.build --no-deps-check"
		for _, e in o.escript do
			beam.install_escript(b, b.cwd / e)
		end
		return
	end
	local release = b.out / "lib" / b.spec.name
	b.run { "mix release --overwrite --path ?", release }
	local bin = b.out / "bin"
	for _, f in (release / "bin"):children() do
		(bin / f.name):link(`../lib/{b.spec.name}/bin/{f.name}`)
	end
end

return mix
