--!strict
-- Runs pnpm offline with fetch.pnpmDeps as a file:// registry. pnpm still checks the integrity of each tarball.
-- Installs the pruned package as lib/node_modules/<name>
local node_common = require "../node_common"
local types = require "../types"

type Build = types.Build
type Options = { root: string, deps: string, script: string?, flags: { string } }

local pnpm = {}

pnpm.options = {
	script = { default = "build", nullable = true, doc = "package.json script `build` runs (null: none)" },
	flags = { default = {}, doc = "extra arguments for pnpm install" },
}

function pnpm.setup(b: Build, o: Options)
	local settings: { [string]: string } = {
		-- pnpm 11 needs a host part, which names a cache directory, and opens tarballs at the URL without
		-- "file:". With "file:/" plus the store path, the host is "nix" and the file is //nix/store/…
		registry = `file:/{o.deps}/registry/`,
		store_dir = `{b.build}/pnpm-store`,
		offline = "true",
		pm_on_fail = "ignore", -- ignore the pnpm version in package.json's packageManager
		minimum_release_age = "0", -- the release age check needs registry metadata that we do not have
		side_effects_cache = "false",
		update_notifier = "false",
		loglevel = "warn",
	}
	for k, v in settings do
		-- pnpm 10 reads npm_config_*, pnpm 11 only pnpm_config_*
		b.env[`npm_config_{k}`] = v
		b.env[`pnpm_config_{k}`] = v
	end
	b.env.NODE_OPTIONS = "--no-deprecation"
	b.run { "pnpm install --offline --frozen-lockfile --ignore-scripts ?", o.flags }
	node_common.after_install(b)
end

function pnpm.build(b: Build, o: Options)
	if o.script then
		b.run { "pnpm run ?", o.script }
	end
end

function pnpm.test(b: Build)
	b.run "pnpm test"
end

function pnpm.install(b: Build)
	b.run "pnpm prune --prod --ignore-scripts"
	node_common.install_tree(b)
end

return pnpm
