--!strict
-- Installs a deno application as lib/<name>/, including its DENO_DIR, with a launcher in bin/ for each
-- `deno.entry`. We do not use `deno compile`, because it appends to upstream's denort binary, which would need
-- relinking first
local core = require "../core"
local lists = require "../lists"
local types = require "../types"

type Build = types.Build
type Options = {
	root: string,
	deps: string,
	entry: { [string]: string },
	permissions: { string },
	check: boolean,
	flags: { string },
}

local deno = {}

deno.options = {
	entry = {
		default = {},
		type = "record",
		doc = "bin name -> module path: each becomes bin/<name> running `deno run` on it",
	},
	permissions = { default = { "-A" }, doc = "permission flags for run and test" },
	check = { default = true, doc = "deno check the entry points" },
	flags = { default = {}, doc = "extra arguments for deno run and deno test" },
}

-- deno writes gen/ and *_cache_v2 into DENO_DIR, so it needs a writable copy
function deno.setup(b: Build, o: Options)
	local dir = b.build / "deno-dir"
	b.path(o.deps):copy(dir)
	b.env.DENO_DIR = dir.text
	b.env.DENO_NO_UPDATE_CHECK = "1"
	b.env.NO_COLOR = "1"
end

function deno.build(b: Build, o: Options)
	if o.check and next(o.entry) then
		local modules: { string } = {}
		for _, module in o.entry do
			table.insert(modules, module)
		end
		b.run { "deno check --cached-only --frozen ?", modules }
	end
end

function deno.test(b: Build, o: Options)
	b.run { "deno test --cached-only --frozen ? ?", o.permissions, o.flags }
end

function deno.install(b: Build, o: Options)
	local program = core.dep_root(b, "deno", "deno applications run on it") / "bin/deno"
	local app = b.out / "lib" / b.spec.name
	core.project_dir(b, o.root):copy(app)
	b.path(o.deps):copy(app / "deno-dir")
	local args: { string } = { "run", "--cached-only", "--frozen" }
	for _, name in { "deno.json", "deno.jsonc" } do
		if (app / name):exists() then
			table.insert(args, `--config={app}/{name}`)
		end
	end
	args = lists.concat(args, o.permissions, o.flags)
	for name, module in o.entry do
		core.write_launcher(b, name, program, lists.concat(args, { `{app}/{module}` }) :: { any }, {
			DENO_DIR = `{app}/deno-dir`,
			DENO_NO_UPDATE_CHECK = "1",
		})
	end
end

return deno
