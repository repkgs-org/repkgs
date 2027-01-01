--!strict
-- Runs npm ci with fetch.npmDeps, a package-lock.json whose `resolved` fields point to tarballs in the store.
-- npm still checks their integrity. Installs the pruned package as lib/node_modules/<name>
local node_common = require "../node_common"
local types = require "../types"

type Build = types.Build
type Options = { root: string, deps: string, script: string?, flags: { string } }

local npm = {}

npm.options = {
	script = { default = "build", nullable = true, doc = "package.json script `build` runs (null: none)" },
	flags = { default = {}, doc = "extra arguments for npm ci" },
}

function npm.setup(b: Build, o: Options)
	local env = b.env
	env.npm_config_cache = `{b.build}/npm-cache`
	env.npm_config_offline = "true"
	env.npm_config_progress = "false"
	env.npm_config_audit = "false"
	env.npm_config_fund = "false"
	env.npm_config_update_notifier = "false"
	env.npm_config_loglevel = "warn"
	env.NODE_OPTIONS = "--no-deprecation"
	local lock = b.cwd / "package-lock.json"
	(b.path(o.deps) / "package-lock.json"):real():copy(lock)
	b.run { "npm ci --ignore-scripts ?", o.flags }
	node_common.after_install(b)
end

function npm.build(b: Build, o: Options)
	if o.script then
		b.run { "npm run ?", o.script }
	end
end

function npm.test(b: Build)
	b.run "npm test"
end

function npm.install(b: Build)
	b.run "npm prune --omit=dev --ignore-scripts"
	node_common.install_tree(b)
end

return npm
