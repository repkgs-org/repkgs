--!strict
-- Installs a bun project offline from fetch.bunDeps to lib/node_modules/<name>
local node_common = require "../node_common"
local types = require "../types"

type Build = types.Build
type Options = {
	root: string,
	deps: string,
	script: string?,
	flags: { string },
}

local bun = {}

bun.options = {
	script = { default = "build", nullable = true, doc = "package.json script `build` runs (null: none)" },
	flags = { default = {}, doc = "extra arguments for bun install" },
}

-- bun expects its cache entries as <name>@<version>@@@1, where part of the version may be hashed. See
-- bun-cache.ts
function bun.setup(b: Build, o: Options)
	local cache = b.build / "bun-cache"
	b.env.BUN_INSTALL_CACHE_DIR = cache.text
	b.env.BUN_INSTALL = `{b.build}/bun-home`
	b.env.DO_NOT_TRACK = "1"
	b.run { "bun", b.builder / "systems/bun-cache.ts", o.deps, cache }
	b.run { "bun install --frozen-lockfile --offline --ignore-scripts ?", o.flags }
	node_common.after_install(b)
end

function bun.build(b: Build, o: Options)
	if o.script then
		b.run { "bun run ?", o.script }
	end
end

function bun.test(b: Build)
	b.run "bun test"
end

function bun.install(b: Build)
	node_common.install_tree(b)
end

return bun
