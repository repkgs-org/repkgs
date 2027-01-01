--!strict
-- The stages discover, resolve, decide, apply and verify (docs/uptrack.md). `resolve` runs hooks and queries
-- for all packages in parallel, so it must not write files. `decide` neither reads the network nor writes
local cli = require "../../../../tools/cli"
local clock = require "./clock"
local datasource = require "./datasource"
local http = require "./http"
local lists = require "../../../../builder/lists"
local nix = require "./nix"
local purl = require "./purl"
local sources_toml = require "./sources_toml"
local strings = require "../../../../builder/strings"
local sys_libs = require "../../../../builder/sys_libs"
local types = require "../../../../builder/types"
local unpack = require "../../../../builder/fetch/unpack"
local version = require "./version"

local w = strings.words
local insert = table.insert

type Build = types.Build
type Path = types.Path
type Candidate = datasource.Candidate

-- The stages that an update.luau beside sources.toml can replace
export type Hook = {
	resolve: ((b: Build, package: Package) -> { Candidate })?,
	files: ((b: Build, entry: Package) -> { [string]: string })?,
	verify: ((b: Build, package: Package) -> Verified)?,
}
local HOOKS = w "resolve files verify"

export type Package = sources_toml.Sources & {
	name: string,
	dir: Path,
	file: Path,
	tracked: boolean,
	hook: Hook,
	-- Set by resolve
	candidates: { Candidate }?,
	error: string?,
	-- Set by decide. `to` is nil when there is no update, and `note` explains why. `line` lists newer releases
	-- on the pinned release line when `to` leaves it. `new_pin` is the [pin] to write
	from: string?,
	to: string?,
	note: string?,
	line: { string }?,
	candidate: Candidate?,
	new_pin: any?,
	sources: { { key: string, url: string, unpack: boolean } }?,
}
export type Verified = { verified: boolean, took: number, log: string?, closure: number? }

local pipeline = {}

local function load_hook(b: Build, file: Path): Hook
	if not file:exists() then
		return {}
	end
	-- `require` only accepts paths relative to this file
	local path = strings.cut_end(file:from(b.builder / "../pkgs/up/uptrack/src"), ".luau")
	local hook = (require :: any)(path)
	for name in hook do
		assert(table.find(HOOKS, name), `{file}: unknown stage {name}. Known: {table.concat(HOOKS, " ")}`)
	end
	return hook
end

function pipeline.package(b: Build, file: Path): Package
	local package: any = sources_toml.read(b, file)
	package.name = file.parent.name
	package.dir = file.parent
	package.file = file
	package.tracked = package.upstream.purl ~= nil
	package.hook = load_hook(b, file.parent / "update.luau")
	return package
end

function pipeline.discover(b: Build, dir: Path): { Package }
	return lists.map(dir:files "sources.toml", function(file: Path): Package
		return pipeline.package(b, file)
	end)
end

-- [watch] takes precedence over the purl
local function watched(package: Package): purl.Purl
	local w = package.watch
	if w.purl then
		return purl.parse(w.purl)
	elseif w.url then
		return { type = "generic", namespace = "", name = package.name, qualifiers = w :: any }
	end
	return purl.parse(package.upstream.purl :: string)
end

function pipeline.resolve(b: Build, packages: { Package }): { Package }
	local answers = http.batch(b, packages, function(package: Package): { Candidate }
		local resolve = package.hook.resolve
		return if resolve then resolve(b, package) else datasource.versions(b, watched(package))
	end)
	for i, package in packages do
		package.candidates = if answers[i].ok then answers[i].value else {}
		package.error = if answers[i].ok then nil else tostring(answers[i].value)
	end
	return packages
end

-- Returns the newest release with the same major.minor and the newest with the same major as `current`, unless
-- `best` is already on that line. Security releases for an old line would otherwise be hidden by a new major
-- version
local function on_line(current: string, best: string, versions: { string }): { string }
	local function part(v: string, count: number): string
		local parts = strings.gsub(v, "^[vV](%d)", "%1"):split "."
		return table.concat(parts, ".", 1, math.min(count, #parts))
	end
	local out: { string } = {}
	for _, count in { 2, 1 } do
		local line = part(current, count)
		local newest = if part(best, count) == line
			then nil
			else version.max(lists.filter(versions, function(v)
				return part(v, count) == line and version.cmp(v, current) > 0
			end))
		if newest then
			insert(out, newest)
		end
	end
	return lists.unique(out)
end

-- Copies the candidate into [pin] without the fields that only uptrack uses. Extra keys from a resolve hook are
-- kept, so that URLs can use them as {key}
local function pin_of(b: Build, c: Candidate): any
	local pin: { { any } } = { { "version", c.version } }
	if c.tag then
		insert(pin, { "tag", c.tag })
	end
	if c.date then
		insert(pin, { "date", clock.date(clock.parse(c.date)) })
	end
	for _, key in lists.without(lists.keys(c), w "version tag date prerelease url sha256") do
		insert(pin, { key, c[key] })
	end
	return b.json.object(pin)
end

-- Expands {key} for every [pin] key, plus {version_} (underscores for dots), {major} and {minor}. {tag}
-- defaults to the version. Has to match nix/sources.nix
local function expand(template: string, pin: any): string
	local parts = pin.version:split "."
	local vars: { [string]: string } = {
		tag = pin.version,
		version_ = table.concat(parts, "_"),
		major = parts[1],
		minor = parts[2] or "0",
	}
	for key, value in pin do
		if key ~= "sys" then
			vars[key] = tostring(value)
		end
	end
	return strings.gsub(template, "{([%w_-]+)}", vars)
end

local function decide(b: Build, package: Package, prerelease: boolean)
	local u, current = package.upstream, package.pin.version :: string?
	local candidates = package.candidates or {}
	package.from, package.to = current, nil
	if package.error then
		package.note = package.error
		return
	elseif #candidates == 0 then
		package.note = "datasource returned no versions"
		return
	end
	local allowed = lists.filter(candidates, function(c)
		return (prerelease or u.prerelease == true or not c.prerelease) and version.satisfies(c.version, u.allow)
	end)
	-- `every` is the minimum age of a release
	local min_age = if u.every then clock.duration(u.every) else 0
	local eligible = lists.filter(allowed, function(c: Candidate): boolean
		return min_age == 0 or not c.date or clock.now(b) - clock.parse(c.date) >= min_age
	end)
	local versions = lists.map(eligible, function(c)
		return c.version
	end)
	local best = version.max(versions)
	if not best then
		package.note = `all {#candidates} candidates filtered by allow/prerelease/every`
		return
	elseif current and version.cmp(best, current) <= 0 then
		return
	end
	local chosen = lists.filter(eligible, function(c)
		return c.version == best
	end)[1]
	local pin = pin_of(b, chosen)
	-- Extra keys that no hook returned were written by hand, so their new values are unknown
	local lost = lists.without(lists.keys(package.pin), lists.concat(w "tag date sys", lists.keys(pin)))
	if #lost > 0 then
		package.note = `{best} is out, but no hook returns {table.concat(lost, ", ")} for [pin]. Edit [pin] and run `
			.. `\`uptrack rehash {package.name}\`, or add it to update.luau`
		return
	end
	local previews: { string } = {}
	for _, c in candidates do
		if c.prerelease and version.cmp(c.version, best) > 0 then
			insert(previews, c.version)
		end
	end
	local ignored = version.max(previews)
	local line = if current then on_line(current, best, versions) else {}
	local notes: { string } = {}
	if #line > 0 then
		insert(notes, `also on the line of {current}: {table.concat(line, " ")}`)
	end
	if chosen.date then
		insert(notes, `released {clock.date(clock.parse(chosen.date))}`)
	end
	if #allowed > #eligible then
		insert(notes, `{#allowed - #eligible} newer held by every={u.every}`)
	end
	if ignored then
		insert(notes, `pre-release {ignored} ignored`)
	end
	package.to, package.line, package.candidate, package.new_pin = best, line, chosen, pin
	package.note = table.concat(notes, ", ")
	package.sources = lists.map(package.source, function(s)
		return { key = s.key, url = expand(s.url, pin), unpack = s.unpack ~= false }
	end)
end

function pipeline.decide(b: Build, packages: { Package }, prerelease: boolean?): { Package }
	for _, package in packages do
		decide(b, package, prerelease == true)
	end
	return packages
end

-- Returns the hash that nix/sources.nix expects: the NAR hash of the unpacked tree, or the hash of the file for
-- `unpack = false`. `sys` lists our libraries that the lock files in `lock_dirs` can link
-- (builder/sys_libs.luau)
local function prefetch(
	b: Build,
	url: string,
	unpacked: boolean,
	lock_dirs: { string }?
): { hash: string, sys: { string } }
	local text = nix.output(b, `prefetch {url}`, { w "nix store prefetch-file --json", url })
	local file = b.json.decode(text)
	if not unpacked then
		return { hash = file.hash, sys = {} }
	end
	return cli.with_temp_dir(b, function(dir): { hash: string, sys: { string } }
		local tree = dir / "src"
		unpack(b, b.path(file.storePath), tree)
		local hash = nix.output(b, "nix hash path", { w "nix hash path --sri --type sha256", tree })
		return { hash = hash, sys = sys_libs.wanted(b, tree, lock_dirs) }
	end)
end

-- Replaces `sys` and keeps it as the last key. An empty list removes it
local function with_sys(b: Build, pin: any, sys: { string }): any
	local kept = lists.filter(b.json.pairs(pin), function(p)
		return p[1] ~= "sys"
	end)
	return b.json.object(if #sys > 0 then lists.concat(kept, { { "sys", sys } :: { any } }) else kept)
end

local function save(b: Build, file: Path, hashes: { [string]: string }, pin: any)
	file:write(sources_toml.edit(b, file:read(), hashes, pin))
	-- Same format as treefmt, so that updates commit clean
	if b.which "taplo" then
		nix.output(b, `taplo format {file}`, { "taplo", "format", file })
	end
end

-- Writes `hash` for every [[source]], and `pin` plus `sys` as [pin]. `known` maps source keys to hashes
-- published by upstream, which need no download
local function pin_sources(b: Build, package: Package, pin: any, known: { [string]: string })
	local hashes: { [string]: string }, sys = {}, {} :: { string }
	for _, s in package.source do
		local url = expand(s.url, pin)
		b.log("", `  {url}`)
		-- The URL of a frozen source does not follow the pin
		local hash = if s.frozen then s.hash else known[s.key]
		if not hash then
			local p = prefetch(b, url, s.unpack ~= false, s.lock_dirs)
			hash, sys = p.hash, lists.concat(sys, p.sys)
		end
		hashes[s.key] = hash :: string
	end
	if package.locks.hackage then
		-- There is no lock file in the source. The lock step sets `sys` instead (set_sys)
		sys = package.pin.sys or {}
	end
	sys = lists.unique(sys)
	table.sort(sys)
	if #sys > 0 then
		b.log("", `  sys: {table.concat(sys, " ")}`)
	end
	save(b, package.file, hashes, with_sys(b, pin, sys))
end

-- For ecosystems without a lock file in the source (locks.add)
function pipeline.set_sys(b: Build, package: Package, sys: { string })
	local pin = sources_toml.read(b, package.file).pin
	if table.concat(pin.sys or {}, " ") ~= table.concat(sys, " ") then
		b.log("", `  sys: {table.concat(sys, " ")}`)
		save(b, package.file, {}, with_sys(b, pin, sys))
	end
end

-- Updates all hashes and `sys` at the current version, for example after editing a URL. Does not run the
-- `files` hook
function pipeline.rehash(b: Build, package: Package)
	if not package.pin.version then
		error(`{package.file}: no [pin] version to rehash at`, 0)
	end
	pin_sources(b, package, package.pin, {})
end

-- Writes the decided update into sources.toml, then the files from the `files` hook
function pipeline.apply(b: Build, entry: Package)
	local c = entry.candidate :: Candidate
	-- Upstream publishes the sha256 of the archive, which only helps when the file is kept as it is
	local known: { [string]: string } = {}
	for _, s in entry.sources or {} do
		if not s.unpack and c.sha256 and s.url == c.url then
			known[s.key] = nix.sri(b, { c.sha256 })[1]
		end
	end
	pin_sources(b, entry, entry.new_pin, known)
	if entry.hook.files then
		for path, content in entry.hook.files(b, entry) do
			(entry.dir / path):write(content)
			b.log("", `  wrote {path}`)
		end
	end
end

function pipeline.verify(b: Build, package: Package): Verified
	if package.hook.verify then
		return package.hook.verify(b, package)
	end
	local r: types.Result
	local took = math.round(cli.elapsed(function()
		r = b.try { "nix-build ? -A ? --no-out-link", nix.root(b), package.name }
	end))
	if r.code ~= 0 then
		return { verified = false, took = took, log = nix.tail(r.err, 40) }
	end
	local out = nix.tail(r.out, 1)
	local info = b.json.decode(nix.output(b, "nix path-info", { w "nix path-info -S --json", out }))
	return { verified = true, took = took, closure = b.json.pairs(info)[1][2].closureSize }
end

return pipeline
