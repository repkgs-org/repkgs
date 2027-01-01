--!strict
-- Lets locked third-party packages use our C libraries instead of bundled copies. uptrack writes the libraries
-- a lock can link to `sys` in sources.toml, and nix/package.nix adds them as dependencies. Build systems then
-- apply the settings for those present and check that `sys` still matches the lock.
-- The table is sys-libs.json: per ecosystem, a locked name maps to `pkg` and `env`, where {root} stands for the
-- library's store path. Go entries also have `tags` and gems `flags`. Python entries may lack `pkg` and have
-- `tools` (build programs by package name) and `configSettings`. Linking a system library is a decision, so
-- packages that always vendor (ring, aws-lc-sys, modernc.org/sqlite) or only bind to the OS have no entry.
-- `absent` lists libraries without a package. They stay in `sys`, and the locked package uses its own copy
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Build = types.Build
type Path = types.Path
type Dep = types.Dep
type Active = { locked: string, entry: any, root: Path }

local sys_libs = {}

function sys_libs.tables(b: Build): any
	return b.json.read(b.builder / "sys-libs.json")
end

-- Parsers for the package names in each lock file format
local function toml_names(b: Build, text: string): { string }
	return lists.map(b.toml.decode(text).package or {}, function(p: any): string
		return p.name
	end)
end
local function matches(pattern: string): (Build, string) -> { string }
	return function(_, text)
		local names = {}
		for name in string.gmatch("\n" .. text, pattern) do
			insert(names, name)
		end
		return names
	end
end
local LOCKS: { { ecosystem: string, file: string, names: (Build, string) -> { string } } } = {
	{ ecosystem = "cargo", file = "Cargo.lock", names = toml_names },
	{ ecosystem = "go", file = "go.sum", names = matches "%f[^\n]([^ \n]+)" },
	{ ecosystem = "python", file = "uv.lock", names = toml_names },
	{ ecosystem = "gems", file = "Gemfile.lock", names = matches "%f[^\n]    ([%w_.-]+) %(" },
}

-- Our packages that the locked `names` can link, sorted
function sys_libs.wanted_for(b: Build, ecosystem: string, names: { string }): { string }
	local entries, found = sys_libs.tables(b)[ecosystem], {}
	for _, name in names do
		if entries[name] and entries[name].pkg then
			insert(found, entries[name].pkg)
		end
	end
	return lists.sorted(found)
end

-- Our packages that the lock files in `source` can link, sorted. This is what `sys` should contain. `dirs` is
-- `lock_dirs` of sources.toml and defaults to the top directory
function sys_libs.wanted(b: Build, source: Path, dirs: { string }?): { string }
	local found: { string } = {}
	for _, dir in dirs or { "." } do
		local locked = false
		for _, lock in LOCKS do
			local file = source / dir / lock.file
			if file:exists() then
				locked = true
				found = lists.concat(found, sys_libs.wanted_for(b, lock.ecosystem, lock.names(b, file:read())))
			end
		end
		-- The directory may have moved upstream
		assert(locked or not dirs, `lock_dirs in sources.toml: no lock file in {dir}`)
	end
	return lists.sorted(found)
end

-- Fails when the lock can link a library that `sys` does not name, because the pin is stale. `sys` is nil
-- without a sources.toml. Libraries that the set lacks on this platform are fine: nix/package.nix drops them
-- and the locked package uses its own copy
function sys_libs.check_names(wanted: { string }, sys: { string }?, command: string)
	local missing = if sys then lists.without(wanted, sys) else {}
	if #missing > 0 then
		error(
			`sys-libs: the lock can link {table.concat(missing, ", ")}, missing from [pin] sys in sources.toml. `
				.. `\`repkgs update {command} <pkg>\` rewrites it`,
			0
		)
	end
end

-- `root` is the project directory of the build system, relative to the source
function sys_libs.check(b: Build, root: string)
	local dirs = b.spec.lock_dirs or { "." }
	assert(
		b.spec.sys == nil or table.find(dirs, root) or #sys_libs.wanted(b, b.src / root) == 0,
		`sys-libs: uptrack does not read the lock file in {root}. Add {root} to lock_dirs of its [[source]] in `
			.. "sources.toml and run `repkgs update rehash <pkg>`"
	)
	sys_libs.check_names(sys_libs.wanted(b, b.src, b.spec.lock_dirs), b.spec.sys, "rehash")
end

-- Python packages that must be built from their sdist, so that they link our library
function sys_libs.sdist_packages(b: Build): { string }
	local names = {}
	for name, entry in sys_libs.tables(b).python do
		if entry.pkg then
			insert(names, name)
		end
	end
	return names
end

-- Entries whose library is among our dependencies
local function active(b: Build, ecosystem: string): { Active }
	local found: { Active } = {}
	local entries = sys_libs.tables(b)[ecosystem]
	for _, d in b.deps do
		for locked, entry in entries do
			if d.name == entry.pkg then
				insert(found, { locked = locked, entry = entry, root = d.root })
			end
		end
	end
	return found
end

-- When two entries set the same variable, the last one wins
function sys_libs.env_for(b: Build, ecosystem: string): { [string]: string }
	local vars: { { any } } = {}
	for _, a in active(b, ecosystem) do
		for name, value in a.entry.env do
			insert(vars, { name, strings.replace(value, "{root}", a.root) })
		end
	end
	return b.json.object(vars)
end

-- Build tags that switch Go modules to the system library
function sys_libs.go_tags(b: Build): { string }
	local tags: { string } = {}
	for _, a in active(b, "go") do
		tags = lists.concat(tags, a.entry.tags or {})
	end
	return lists.unique(tags)
end

-- Maps each gem to its `bundle config build.<gem>` argument
function sys_libs.gem_build_flags(b: Build): { [string]: string }
	local flags: { { any } } = {}
	for _, a in active(b, "gems") do
		if #a.entry.flags > 0 then
			insert(flags, { a.locked, strings.replace(table.concat(a.entry.flags, " "), "{root}", a.root) })
		end
	end
	return b.json.object(flags)
end

return sys_libs
