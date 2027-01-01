--!strict
-- Shared by the Node.js package managers: setup after installing dependencies, and installing the project
-- itself
local core = require "./core"
local strings = require "./strings"
local types = require "./types"

type Build = types.Build

local node_common = {}

-- Makes the tools in node_modules/.bin runnable. Prebuilt .node addons in there (rollup, esbuild) need
-- libgcc_s.so.1
function node_common.after_install(b: Build)
	local modules = b.cwd / "node_modules"
	core.fix_shebangs(b, modules) -- prepare.luau only fixed the source tree
	b.env.PATH = b.join_paths { `{modules}/.bin`, b.env.PATH }
	b.env.LD_LIBRARY_PATH = `{core.tool_root(b, "libgcc-shim")}/lib`
end

-- Installs the project to lib/node_modules/<name> and links the `bin` entries of its package.json
function node_common.install_tree(b: Build)
	local tree = b.out / "lib/node_modules" / b.spec.name
	local bin = (b.out / "bin"):mkdir()
	b.cwd:copy(tree)
	local package = b.json.read(b.cwd / "package.json")
	local bins = package.bin or {}
	if type(bins) == "string" then -- a single program, named after the package without its scope
		bins = { [strings.basename(package.name)] = bins }
	end
	for name, file in bins do
		(bin / name):link(`{tree}/{file}`)
	end
end

return node_common
