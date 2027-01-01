--!strict
-- Runs yarn classic offline with fetch.yarnDeps as its mirror directory. yarn still checks the integrity of
-- each tarball. Installs the pruned package as lib/node_modules/<name>
local node_common = require "../node_common"
local strings = require "../strings"
local types = require "../types"

local w = strings.words

type Build = types.Build
type Options = { root: string, deps: string, script: string?, flags: { string } }

local yarn = {}

yarn.options = {
	script = { default = "build", nullable = true, doc = "package.json script `build` runs (null: none)" },
	flags = { default = {}, doc = "extra arguments for yarn install" },
}

local INSTALL = w "yarn install --offline --frozen-lockfile --ignore-scripts"
local QUIET = { "--non-interactive", "--no-progress" }

function yarn.setup(b: Build, o: Options)
	b.env.YARN_CACHE_FOLDER = `{b.build}/yarn-cache`
	b.env.YARN_YARN_OFFLINE_MIRROR = o.deps
	b.env.YARN_ENABLE_PROGRESS_BARS = "false"
	b.env.YARN_DISABLE_SELF_UPDATE_CHECK = "true"
	b.env.NODE_OPTIONS = "--no-deprecation"
	b.run { INSTALL, QUIET, o.flags }
	node_common.after_install(b)
end

function yarn.build(b: Build, o: Options)
	if o.script then
		b.run { "yarn run --offline ?", o.script }
	end
end

function yarn.test(b: Build)
	b.run "yarn test --offline"
end

function yarn.install(b: Build, o: Options)
	b.run { INSTALL, "--production", QUIET, o.flags }
	node_common.install_tree(b)
end

return yarn
