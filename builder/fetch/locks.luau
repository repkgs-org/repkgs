--!strict
-- Parses lock files into rows for dyn_drv.fetchurls, without running programs or reading files.
-- `packages` parameters are JSON objects, so loops keep the order of the lock file
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local npm_registry = require "./npm_registry"
local strings = require "../strings"
local urls = require "./urls"

local insert = table.insert

type Row = dyn_drv.Row
type Hashed = { name: string, version: string, sha256: string }

local locks = {}

local function lines(text: string): { string }
	return strings.lines(strings.replace(text, "\r\n", "\n"))
end

-- Entries without a hash cannot be fetched. Failing here is clearer than a missing dependency later in the
-- build
local function refuse(what: string, entries: { string })
	assert(#entries == 0, `{what}: {table.concat(entries, ", ")}`)
end

local function is_sha256(text: string): boolean
	return #text == 64 and text:match "^%x+$" ~= nil
end

-- An unknown format could have packages in a section that is not read, which would only show up as a missing package
-- in the build
function locks.check_version(what: string, version: any, supported: { number })
	assert(
		table.find(lists.map(supported, tostring), tostring(version)),
		`{what} has version {version}, supported: {table.concat(supported, ", ")}. Regenerate it, or add the format to `
			.. "builder/fetch"
	)
end

-- npm ------------------------------------------------------------------------------------------------

local function is_remote(package: any): boolean
	return package.resolved ~= nil and package.link ~= true
end

type Tarball = { file: string, url: string, integrity: string }

-- Bundled dependencies have no `resolved`, and workspace links resolve to a directory
function locks.npm(packages: any): { Tarball }
	local rows: { Tarball }, foreign, unhashed = {}, {}, {}
	for path, package in packages do
		if not is_remote(package) then
			continue
		elseif not package.resolved:match "^https?://" then
			insert(foreign, path)
		elseif not package.integrity then
			insert(unhashed, path)
		else
			local url = package.resolved
			insert(rows, { file = strings.basename(urls.parse(url).path), url = url, integrity = package.integrity })
		end
	end
	refuse("npmDeps: unsupported `resolved` (git/file) for", foreign)
	refuse("npmDeps: no `integrity` for", unhashed)
	-- The same tarball can appear under several node_modules paths
	return lists.unique(rows, function(row)
		return row.url
	end)
end

-- Points `resolved` at the store tarballs, in place
function locks.npm_relock(packages: any, by_url: { [string]: string })
	for _, package in packages do
		if is_remote(package) then
			package.resolved = `file:{by_url[package.resolved]}`
		end
	end
end

-- pnpm -----------------------------------------------------------------------------------------------

-- IDs of the configDependencies and their optionalDependencies. pnpm does not follow deeper levels
local function config_dependencies(env: any): { string }
	local project = (env.importers or {})["."] or {}
	local ids: { string }, optional = {}, {}
	for name, d in project.configDependencies or {} do
		local id = `{name}@{d.version}`
		insert(ids, id)
		local snapshot = (env.snapshots or {})[id] or {}
		for below, version in snapshot.optionalDependencies or {} do
			insert(optional, `{below}@{version}`)
		end
	end
	return lists.concat(ids, optional)
end

-- The files are laid out as a registry mirror, because pnpm derives the same paths from the lock.
-- pnpm 11 can put an "env" document before the project's lock. It locks pnpm itself
-- (packageManagerDependencies, unused with pm_on_fail=ignore) and the configDependencies, which `pnpm install`
-- fetches before it reads the project's lock
function locks.pnpm(lock: any): { Row }
	local env, main = {} :: any, lock
	if lock[1] then
		env, main = lock[1], lock[2]
	end
	local version = tostring(main.lockfileVersion or "0")
	assert(
		strings.starts(version, "9."),
		`pnpmDeps: pnpm-lock.yaml version {version}, only 9.x is supported (pnpm >= 9)`
	)
	local rows: { Row }, foreign = {}, {}
	local function add(key: string, resolution: any)
		if not (resolution and resolution.integrity) then
			insert(foreign, key)
			return
		end
		local id = npm_registry.split_id(key)
		local url = resolution.tarball or npm_registry.tarball_url(id.name, id.version)
		local file = strings.gsub(urls.parse(url).path, "^/+", "")
		insert(rows, { to = `registry/{file}`, file = file, url = url, integrity = resolution.integrity })
	end
	for key, package in main.packages or {} do
		add(key, package.resolution)
	end
	local config = config_dependencies(env)
	for key, package in env.packages or {} do
		if table.find(config, key) then
			add(key, package.resolution)
		end
	end
	refuse("pnpmDeps: no integrity (git/file/directory resolution) for", foreign)
	return lists.unique(rows, function(row)
		return row.file
	end)
end

-- yarn -----------------------------------------------------------------------------------------------

type YarnEntry = { keys: string, resolved: string?, integrity: string? }

-- yarn.lock v1 has its own format: unindented `"a@^1", b@2:` headers, followed by `field value` lines indented
-- by two spaces, with optional quotes around the value
local function yarn_entries(text: string): { YarnEntry }
	assert(
		not strings.has(text, "__metadata:"),
		"yarnDeps: yarn.lock is yarn berry (v2+), only yarn classic v1 is supported"
	)
	local out: { YarnEntry } = {}
	for _, line in lines(text) do
		if line == "" or strings.starts(line, "#") then
			continue
		elseif not strings.starts(line, " ") then
			insert(out, { keys = strings.gsub(line, ":+$", "") })
			continue
		end
		-- Only match two spaces: deeper lines are dependencies, and one could be named `resolved`
		local field, value = line:match '^  (%S+) "?([^"]*)"?%s*$'
		local entry = out[#out]
		if entry and field == "resolved" then
			entry.resolved = value
		elseif entry and field == "integrity" then
			entry.integrity = value
		end
	end
	return out
end

-- The file name that yarn looks up in its offline mirror
local function mirror_name(url: string): string
	local path = urls.parse(url).path
	local scope, base = path:match "^/(@[^/]+)/", strings.basename(path)
	return if scope then `{scope}-{base}` else base
end

function locks.yarn(text: string): { Row }
	local rows: { Row }, foreign, unhashed = {}, {}, {}
	for _, e in yarn_entries(text) do
		local r = e.resolved
		if not r then -- workspace / link: / file:
			continue
		elseif
			not r:match "^https?://"
			or r:match "%.git#"
			or strings.ends(r, ".git")
			or strings.has(r, "/tarball/")
			or strings.has(r, "codeload.github.com")
		then
			insert(foreign, e.keys)
		elseif not e.integrity then
			insert(unhashed, e.keys)
		else
			local url = r:split("#")[1]
			local file = mirror_name(url)
			insert(rows, { to = file, file = file, url = url, integrity = e.integrity })
		end
	end
	refuse("yarnDeps: unsupported `resolved` (git/github/file) for", foreign)
	refuse("yarnDeps: no `integrity` (yarn < 1.10 lock, run `yarn install` once with a current yarn 1.x) for", unhashed)
	-- Two registry hosts can serve the same name and version, which share one file in the mirror
	return lists.unique(rows, function(row)
		return row.file
	end)
end

-- bun ------------------------------------------------------------------------------------------------

type BunRow = { id: string, dir: string, file: string, url: string, integrity: string }

-- Entries are [id, registry, metadata, integrity], or just [id] for a workspace member
function locks.bun(packages: any): { BunRow }
	local rows: { BunRow }, foreign = {}, {}
	for _, entry in packages do
		local id, registry, integrity = entry[1], entry[2], entry[4]
		if integrity and strings.starts(integrity, "sha512-") then
			local package = npm_registry.split_id(id)
			local flat = npm_registry.flat_name(package.name)
			insert(rows, {
				id = id,
				dir = `p/{flat}@{package.version}`,
				file = `{flat}-{package.version}.tgz`,
				url = npm_registry.tarball_url(package.name, package.version, registry),
				integrity = integrity,
			})
		elseif not strings.has(id, "@workspace:") then
			insert(foreign, id)
		end
	end
	refuse("bunDeps: no integrity (git/github/file dependency) for", foreign)
	return lists.unique(rows, function(row)
		return row.id
	end)
end

-- deno -----------------------------------------------------------------------------------------------

-- "vite@5.0.0_@types+node@20.0.0": the peer suffix starts at the first "_" after the version
function locks.deno_npm_id(key: string): { name: string, version: string }
	return npm_registry.split_id(key:match "^(@?[^@]+@[^_]*)_" or key)
end

-- go -------------------------------------------------------------------------------------------------

-- `zip` is false when go only needs the go.mod of a module, not its source
export type GoModule = { key: string, path: string, version: string, zip: boolean }

-- Returns one entry per module version. go.sum has one line for the source and one for /go.mod, or only the
-- latter
function locks.go_sum(text: string): { GoModule }
	local modules: { GoModule }, by_key = {}, {} :: { [string]: GoModule }
	for _, line in lines(text) do
		if line == "" then
			continue
		end
		local path, of = line:match "^(%S+) (%S+)"
		assert(path and of, `goModules: no version in the go.sum line "{line}"`)
		local version = strings.cut_end(of, "/go.mod")
		local key = `{path}@{version}`
		local module = by_key[key]
		if not module then
			module = { key = key, path = path, version = version, zip = false }
			by_key[key] = module
			insert(modules, module)
		end
		module.zip = module.zip or version == of
	end
	return modules
end

-- The module proxy escapes upper case, also in versions: "github.com/BurntSushi" -> "github.com/!burnt!sushi"
function locks.proxy_case(path: string): string
	return string.lower(strings.gsub(path, "%u", "!%0"))
end

-- gems -----------------------------------------------------------------------------------------------

export type Gem = { name: string, version: string, platform: string, sha256: string }

-- Parses the CHECKSUMS section, with lines like `  name (version[-platform]) sha256=<hex>`. Gems from PATH and
-- GIT sections have no hash there. PATH gems are part of the application's source and skipped, GIT gems are an
-- error
function locks.gems(lock: string): { Gem }
	local out: { Gem }, unhashed = {}, {}
	local in_source: { [string]: boolean } = {}
	local section, checksums = "", false
	for _, line in lines(lock) do
		if line:match "^%S" then
			section = line
			checksums = checksums or section == "CHECKSUMS"
		elseif section == "PATH" then
			-- Deeper lines are dependencies of a gem
			local name = line:match "^    (%S+) %("
			if name then
				in_source[name] = true
			end
		elseif section == "CHECKSUMS" and line ~= "" then
			local name, id, sha256 = line:match "^  (%S+) %(([^)]+)%) sha256=([0-9a-f]+)$"
			if name and id and sha256 and is_sha256(sha256) then
				local version, platform = id:match "^([^-]+)%-(.+)$"
				insert(out, { name = name, version = version or id, platform = platform or "", sha256 = sha256 })
			else
				insert(unhashed, line:match "^  (%S+)" or line)
			end
		end
	end
	assert(
		checksums,
		"gems: Gemfile.lock has no CHECKSUMS section. `bundle lock --add-checksums` (Bundler >= 2.6) adds one"
	)
	refuse(
		"gems: no sha256 in CHECKSUMS (a git dependency has none) for",
		lists.filter(unhashed, function(name)
			return not in_source[name]
		end)
	)
	return out
end

-- hex ------------------------------------------------------------------------------------------------

-- One package per line: "app": {:hex, :name, "version", "inner", [tools], [deps], "hexpm", "outer"}. The outer
-- hash is the hash of the tarball, and old locks lack it. Packages of an organisation have "hexpm:<name>" as
-- repository
function locks.mix(text: string): { Hashed }
	local out: { Hashed }, foreign, unhashed = {}, {} :: { string }, {} :: { string }
	for _, line in lines(text) do
		local app, scm, rest = line:match '^[%%{%s]*"([^"]+)":%s*{:([%w_]+),%s*(.*)$'
		if not (app and scm and rest) then
			continue
		end
		local name, version = rest:match '^:"?([%w_]+)"?, "([^"]+)"'
		local repo, sha256 = rest:match '"([^"]*)", "([0-9a-f]+)"}[},%s]*$'
		if scm ~= "hex" or (repo and repo ~= "hexpm" and is_sha256(sha256 :: string)) then
			insert(foreign, app)
		elseif name and version and repo and sha256 and is_sha256(sha256) then
			insert(out, { name = name, version = version, sha256 = sha256 })
		else
			insert(unhashed, app)
		end
	end
	refuse("hexDeps: mix.lock has entries that are not from hexpm", foreign)
	refuse("hexDeps: mix.lock has no outer hash, which hex >= 0.20 writes, for", unhashed)
	return out
end

-- The first term lists packages as {<<"app">>,{pkg,<<"name">>,<<"version">>},_}, and pkg_hash_ext has the
-- hashes as {<<"app">>, <<"SHA">>}. rebar3 wraps entries of the first term at 80 columns
function locks.rebar(text: string): { Hashed }
	local packages, foreign = {}, {}
	for app, scm, rest in text:gmatch '{<<"([^"]+)">>,%s*{([%w_]+),%s*([^}]*)' do
		local name, version = string.match(rest :: string, '^<<"([^"]+)">>,%s*<<"([^"]+)">>')
		if scm == "pkg" and name and version then
			insert(packages, { app = app, name = name, version = version })
		else
			insert(foreign, app)
		end
	end
	refuse("hexDeps: rebar.lock has non-hex entries", foreign)
	if #packages == 0 then
		return {}
	end
	local section = text:match "{pkg_hash_ext,%[(.-)%]}"
	assert(section, "hexDeps: rebar.lock has no pkg_hash_ext, the tarball hashes that rebar3 >= 3.14 writes")
	local hashes: { [string]: string } = {}
	for app, sha256 in section:gmatch '{<<"([^"]+)">>, <<"([0-9A-F]+)">>}' do
		hashes[app] = string.lower(sha256 :: string)
	end
	local out: { Hashed }, unhashed = {}, {}
	for _, p in packages do
		local sha256 = hashes[p.app]
		if sha256 and is_sha256(sha256) then
			insert(out, { name = p.name, version = p.version, sha256 = sha256 })
		else
			insert(unhashed, p.name)
		end
	end
	refuse("hexDeps: rebar.lock has no pkg_hash_ext entry for", unhashed)
	return out
end

return locks
