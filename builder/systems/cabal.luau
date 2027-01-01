--!strict
-- Builds with cabal against the set's own package repository (locks/hackage.toml). Dependencies are cached in
-- jigd per unit. The cabal store has the same path in every sandbox, because cached units contain it
local build_cache = require "../build_cache"
local lists = require "../lists"
local strings = require "../strings"
local sys_libs = require "../sys_libs"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Options = { root: string, deps: string, flags: { string }, exes: { string }, project: string }
type Unit = { id: string, name: string }

local cabal = {}

cabal.options = {
	flags = {
		default = {},
		doc = "extra arguments for every cabal subcommand (--flags=…, --allow-newer)",
	},
	exes = { default = {}, doc = "exe components to build and install" },
	project = { default = "", doc = "extra cabal.project text (allow-newer:, constraints:)" },
}

local STORE = "/build/cabal-store"

-- cabal names this directory after "Project Unit Id" in `ghc --info`
local function unit_dir(b: Build): Path
	return b.path(b.env.CABAL_UNITS)
end

local function recache(b: Build)
	b.run { "ghc-pkg recache --package-db=?/package.db", unit_dir(b) }
end

function cabal.setup(b: Build, o: Options)
	-- cabal writes an index cache into the repository directory, so it must be writable
	local repo = (b.build / "repo"):mkdir()
	for _, f in b.path(o.deps):glob "*.{tar.gz,cabal}" do
		(repo / f.name):link(f)
	end
	local unit_id = string.match(b.output "ghc --info", '"Project Unit Id","([^"]+)"')
	assert(unit_id, "ghc --info has no Project Unit Id")
	local home = (b.build / "cabal"):mkdir()
	b.env.CABAL_DIR = home.text
	b.env.CABAL_UNITS = `{STORE}/{unit_id}`
	-- Unit ids cover Haskell sources and flags, but not the C compiler, its flags or the C libraries
	b.env.CABAL_UNIT_KEY = build_cache.key(b, "cabal-unit", {}, {}, true);
	(unit_dir(b) / "package.db"):mkdir()
	recache(b) -- ghc refuses a package.db without package.cache
	-- With `semaphore`, cabal passes -jsem to ghc outside the options that unit ids hash. The jsem wrapper
	-- feeds that semaphore from jigd's slots
	local ghc = b.build / "ghc"
	ghc:write(`#!{b.tool "sh"}\nexec {b.tool "jsem"} {b.tool "ghc"} "$@"\n`)
	ghc:make_executable();
	(home / "config"):write(table.concat({
		"repository local",
		`  url: file+noindex://{repo}`,
		`store-dir: {STORE}`,
		`jobs: {b.njobs}`,
		"semaphore: True",
		`with-compiler: {ghc}`,
		`with-hc-pkg: {b.tool "ghc-pkg"}`,
		"",
	}, "\n"));
	(b.cwd / "cabal.project.local"):write(table.concat({
		"program-locations",
		`  gcc-location: {b.tool "cc"}`,
		"package *",
		"  split-sections: True",
		if b.spec.debug then `  ghc-options: -g\n{o.project}` else o.project,
	}, "\n"))
end

-- build, test and list-bin must get the same flags
local function targets(o: Options): { string }
	return lists.concat(
		o.flags,
		lists.map(o.exes, function(e): string
			return `exe:{e}`
		end)
	)
end

-- Only dependencies, not the package itself
local function plan(b: Build): { Unit }
	local file = b.cwd / "dist-newstyle/cache/plan.json"
	local units = lists.filter(b.json.read(file)["install-plan"], function(u: any)
		return u.type == "configured" and u.style == "global"
	end)
	return lists.map(units, function(u: any): Unit
		return { id = u.id, name = u["pkg-name"] }
	end)
end

local function restore(b: Build, units: { Unit })
	local got = b.par(units, function(u): boolean
		local tar = b.build / `{u.id}.tar.zst`
		if not build_cache.restore(b, `{b.env.CABAL_UNIT_KEY}/{u.id}`, tar) then
			return false
		end
		b.run { "bsdtar -xf ? -C ?", tar, unit_dir(b) }
		tar:remove()
		return true
	end)
	recache(b)
	local restored = lists.filter(got, function(hit)
		return hit
	end)
	b.log("cabal", `{#restored}/{#units} units cached`)
end

local function save_units(b: Build, before: { [string]: boolean })
	local dir = unit_dir(b)
	local new = lists.filter(dir:children(), function(u: Path)
		local own = u.name == "package.db" or u.name == "incoming" or strings.starts(u.name, ".")
		return u.kind == "dir" and not own and not before[u.name]
	end)
	b.par(new, function(u: Path): boolean
		-- Units with only executables (alex, happy) have no package.db entry
		local conf = `package.db/{u.name}.conf`
		local members = if (dir / conf):exists() then { u.name, conf } else { u.name }
		local tar = b.build / `{u.name}.tar.zst`
		b.run { "bsdtar -c --zstd -f ? -C ? ?", tar, dir, members }
		build_cache.store(b, `{b.env.CABAL_UNIT_KEY}/{u.name}`, tar)
		tar:remove()
		return true
	end)
	b.log("cabal", `{#new} units stored`)
end

function cabal.build(b: Build, o: Options)
	b.run { "cabal build --dry-run ?", targets(o) }
	local units = plan(b)
	-- Fails when a package binds a C library that [pin] sys does not name
	local names = lists.map(units, function(u): string
		return u.name
	end)
	sys_libs.check_names(sys_libs.wanted_for(b, "hackage", names), b.spec.sys, "lock")
	if b.cache then
		restore(b, units)
	end
	local before: { [string]: boolean } = {}
	for _, u in unit_dir(b):children() do
		before[u.name] = true
	end
	b.run { "cabal build ?", targets(o) }
	if b.cache then
		save_units(b, before)
	end
end

function cabal.test(b: Build, o: Options)
	-- `cabal test` fails with Cabal-7043 when the package has no test suite
	local cabals = b.cwd:files { "*.cabal", "!dist-newstyle/**" }
	local suites = lists.any(cabals, function(f: Path)
		return string.find("\n" .. string.lower(f:read()), "\n%s*test%-suite%s") ~= nil
	end)
	if #cabals > 0 and not suites then
		b.log("cabal", "no test suites")
		return
	end
	b.run { "cabal test --enable-tests ? all:tests", o.flags }
end

function cabal.install(b: Build, o: Options)
	local bin = b.out / "bin"
	for _, e in o.exes do
		-- list-bin accepts only one target
		b.path(b.output { "cabal list-bin ? exe:?", o.flags, e }):real():copy(bin / e)
	end
end

return cabal
