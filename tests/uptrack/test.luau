--!strict
-- Tests uptrack without a network
local strings = require "../../builder/strings"
local cli = require "../../tools/cli"
local clock = require "../../pkgs/up/uptrack/src/clock"
local describe = require "../../pkgs/up/uptrack/src/describe"
local datasource = require "../../pkgs/up/uptrack/src/datasource"
local http = require "../../pkgs/up/uptrack/src/http"
local lock_hackage = require "../../pkgs/up/uptrack/src/lock_hackage"
local pipeline = require "../../pkgs/up/uptrack/src/pipeline"
local plan = require "../../pkgs/up/uptrack/src/plan"
local sources_toml = require "../../pkgs/up/uptrack/src/sources_toml"
local types = require "../../builder/types"

local w = strings.words

type Build = types.Build

local function eq(what: string, got: any, want: any)
	if got ~= want then
		error(`{what}: got {got}, want {want}`, 2)
	end
end

local function fails(what: string, want: string, f: () -> ())
	local ok, message = pcall(f)
	if ok or not strings.has(tostring(message), want) then
		error(`{what}: want a failure with "{want}", got {if ok then "none" else message}`, 2)
	end
end

type Upstream = { allow: string?, every: string?, prerelease: boolean? }

-- Decides for one package. In `versions` a trailing ! marks a pre-release, and @ separates the date
local function decided(b: Build, pin: string, versions: { string }, upstream: Upstream?): any
	local package: any = {
		name = "x",
		upstream = upstream or {},
		source = {
			{ key = "default", url = "https://example.org/x-{version}-{major}_{minor}-{version_}-{tag}{other}" },
		},
		pin = b.json.object { { "version", pin } },
		candidates = {},
	}
	for _, text in versions do
		local v, date = text:match "^([^@]*)@?(.*)$"
		local c: datasource.Candidate =
			{ version = string.gsub(v :: string, "!", ""), prerelease = text:find "!" ~= nil }
		c.date = if date ~= "" then date else nil
		table.insert(package.candidates, c)
	end
	return pipeline.decide(b, { package })[1]
end

-- `to` is the newest version, `line` has the newest releases on the pinned line, so that a new major version
-- does not hide a security release
local function decides(b: Build)
	local function check(what: string, d: any, to: string?, line: string)
		eq(`{what}: to`, d.to, to)
		eq(`{what}: line`, table.concat(d.line or {}, " "), line)
	end
	local pg = decided(b, "18.6", { "19.0", "18.7", "18.6", "17.11" })
	check("a release on the old major version", pg, "19.0", "18.7")
	eq("the note names it", pg.note, "also on the line of 18.6: 18.7")
	local minor = w "4.1.1 3.7.1 3.6.5 3.6.4 3.5.10"
	check("the minor and the major line", decided(b, "3.6.3", minor), "4.1.1", "3.6.5 3.7.1")
	check("only the minor line is left", decided(b, "2.88.3", { "2.90.3", "2.88.4", "2.88.3" }), "2.90.3", "2.88.4")
	check("10 is not on the line of 1", decided(b, "1.9.7", { "10.0.0", "1.9.7" }), "10.0.0", "")
	check("the update stays on the line", decided(b, "8.22.0", { "8.22.1", "8.22.0" }), "8.22.1", "")
	check("no pre-release", decided(b, "18.6", { "19.0", "18.7rc1!", "18.6" }), "19.0", "")
	local pre = decided(b, "18.6", { "19.1rc1!", "19.0" })
	eq("a newer pre-release is named", pre.note, "pre-release 19.1rc1 ignored")
	check("prerelease = true", decided(b, "18.6", { "19.1rc1!", "19.0" }, { prerelease = true }), "19.1rc1", "")
	local allowed = decided(b, "18.6", { "19.0", "18.8", "18.7", "18.6" }, { allow = "!=18.8" })
	check("allow counts", allowed, "19.0", "18.7")
	check("current", decided(b, "19.0", { "19.0", "18.7" }), nil, "")
	eq("current has no note", decided(b, "19.0", { "19.0" }).note, nil)
	eq(
		"nothing allowed",
		decided(b, "1", { "2" }, { allow = "<2" }).note,
		"all 1 candidates filtered by allow/prerelease/every"
	)
	eq("no versions", decided(b, "1", {}).note, "datasource returned no versions")

	local now = clock.now(b)
	local young = clock.date(now - 5 * 86400)
	local held = decided(b, "1.0", { `1.2@{young}T10:00:00Z`, "1.1@2020-01-02T03:04:05Z" }, { every = "30d" })
	eq("every holds a young release", held.to, "1.1")
	eq("and says so", held.note, "released 2020-01-02, 1 newer held by every=30d")
	eq("the pin", b.json.encode(held.new_pin), '{"version":"1.1","date":"2020-01-02"}')

	eq("an url", pg.sources[1].url, "https://example.org/x-19.0-19_0-19_0-19.0{other}")

	-- Plans survive being written to a file
	local dir = (b.cwd / "plan/x"):mkdir()
	local file = dir / "sources.toml"
	file:write [=[
[upstream]
purl = "pkg:gnu/x"
[[source]]
key = "default"
url = "{version}"
[pin]
version = "18.6"
]=]
	pg.file = file
	local again: any = plan.decode(b, plan.encode(b, { pg }))[1]
	eq("the plan has the version", again.to, "19.0")
	eq("the plan has the pin", again.new_pin.version, "19.0")
	eq("and the rest is from the tree", again.pin.version, "18.6")
end

local function dates()
	eq("epoch", clock.parse "1970-01-01", 0)
	eq("time", clock.parse "2026-02-28T23:59:59.123Z", 1772323199)
	eq("zone", clock.parse "2026-03-01T01:59:59+02:00", 1772323199)
	for _, date in { "2024-02-29", "1999-12-31", "2000-03-01", "2026-12-30" } do
		eq("back", clock.date(clock.parse(date)), date)
	end
	eq("duration", clock.duration "2wk", 14 * 86400)
	fails("unit", "Known units", function()
		clock.duration "3 moons"
	end)
end

local TEXT = [==[
# why this package is here
[upstream]
purl = "pkg:github/x/x" # identity

[pin] # tool
version = "1.0"
sys = ["old"]

# the big one
[[source]]
key = "default"
url = "https://example.org/{version}.tar.gz"
hash = "sha256-old" # checked by hand
unpack = false

[[source]]
key = "docs"
url = "https://example.org/{version}-docs.tar.gz"
]==]

local EDITED = [==[
# why this package is here
[upstream]
purl = "pkg:github/x/x" # identity

[pin]
version = "1.1"

# the big one
[[source]]
key = "default"
url = "https://example.org/{version}.tar.gz"
hash = "sha256-new" # checked by hand
unpack = false

[[source]]
key = "docs"
url = "https://example.org/{version}-docs.tar.gz"
hash = "sha256-docs"
]==]

-- An update only changes the lines that the tool owns
local function edits(b: Build)
	local pin = b.json.object { { "version", "1.1" } }
	eq("edit", sources_toml.edit(b, TEXT, { default = "sha256-new", docs = "sha256-docs" }, pin), EDITED)
	eq("only the pin", sources_toml.edit(b, EDITED, {}, pin), EDITED)
	eq("no pin yet", sources_toml.edit(b, "[upstream]\n", {}, pin), '[upstream]\n\n[pin]\nversion = "1.1"\n')

	local file = b.cwd / "sources.toml"
	local function read(text: string): () -> ()
		return function()
			file:write(text)
			sources_toml.read(b, file)
		end
	end
	fails("a key nobody knows", "unknown upstream keys versionning. Known: purl", read '[upstream]\nversionning = "x"')
	fails("no purl", "upstream.purl (or frozen) is required", read '[[source]]\nkey = "a"\nurl = "x"')
	fails(
		"no placeholder",
		"source a url has no {placeholder}",
		read '[upstream]\npurl="p"\n[[source]]\nkey="a"\nurl="x"'
	)
	read '[locks]\ngo = "."'()
	read '[upstream]\nfrozen = "dead"\n[[source]]\nkey = "a"\nurl = "x"'()
end

-- Only a hook can update the extra keys of [pin]
local function extra_keys(b: Build)
	local function decide(candidate: any): any
		local package: any = {
			name = "x",
			upstream = {},
			source = { { key = "default", url = "https://example.org/{version}" } },
			pin = b.json.decode '{"version": "1", "tag": "v1", "date": "2026-01-01", "a": "1", "b": 2, "sys": ["zlib"]}',
			candidates = { candidate },
		}
		return pipeline.decide(b, { package })[1]
	end
	local lost = decide { version = "2", b = 3 }
	eq("a lost key stops the update", lost.to, nil)
	eq(
		"and is named",
		lost.note,
		"2 is out, but no hook returns a for [pin]. Edit [pin] and run `uptrack rehash x`, or add it to update.luau"
	)
	eq("a hook that returns all keys", decide({ version = "2", a = "2", b = 3 }).to, "2")
end

-- The bootstrap applies the patches of glibc, which has no package.nix to name them
local function describes_patches(b: Build)
	local dir = (b.cwd / "glibc"):mkdir();
	(dir / "local.patch"):write ""
	local package: any = {
		name = "glibc",
		dir = dir,
		upstream = { purl = "pkg:gnu/glibc" },
		watch = {},
		pin = { version = "2" },
	}
	local body = describe.render(b, { { package = package, old = { version = "1" } } }, nil, "batch").body
	eq(
		"a patch nobody could try",
		body:match "%- %[ %] `local.patch`[^\n]*",
		"- [ ] `local.patch` not tried: `nix-build -A glibc.src` gives no source"
	)
end

-- Fills the HTTP cache, so that a resolve hook runs without a network
local function answer(b: Build, url: string, body: string)
	local file = b.path(b.env.XDG_CACHE_HOME) / "uptrack" / b.hash(url)
	file:write(b.json.encode(b.json.record({ fetched = clock.now(b), body = body }, { "fetched", "body" })))
end

local function cpython_externals(b: Build)
	local api = "https://api.github.com/repos/python/cpython"
	answer(b, `{api}/releases?per_page=20`, "[]")
	answer(b, `{api}/tags?per_page=100`, '[{"name": "v3.15.0"}, {"name": "v3.14.99"}, {"name": "v3.14.11"}]')
	local raw = "https://raw.githubusercontent.com/python/cpython/v3.14.99/PCbuild/get_externals.bat"
	answer(
		b,
		raw,
		[[
set libraries=
if NOT "%IncludeSSLSrc%"=="false" set libraries=%libraries%     openssl-3.5.10
set libraries=%libraries%                                       sqlite-3.51.0.0
set libraries=%libraries%                                       xz-5.2.5
set libraries=%libraries%                                       zlib-ng-2.3.0
]]
	)
	local package = pipeline.package(b, b.builder / "../pkgs/cp/cpython314/sources.toml")
	local d = pipeline.decide(b, pipeline.resolve(b, { package }))[1]
	eq("cpython314: no problem", d.error, nil)
	eq("cpython314: the newest 3.14", d.to, "3.14.99")
	local pin = d.new_pin
	eq("cpython314: externals", `{pin.zlib_ng} {pin.xz} {pin.sqlite}`, "2.3.0 5.2.5 3.51.0.0")
end

-- Puts a curl first on PATH that answers every request with the status, by the host in the url
local function fake_curl(b: Build)
	local sh = assert(b.which "sh", "no sh")
	local curl = b.cwd / "bin/curl"
	curl:write(`#!{sh}\n` .. [[
n=0
while read -r key eq value; do
  case $key in
    url)
      n=$((n + 1))
      host=${value#*//}
      printf '%s\t%s\t\t\t\n' $n "${host%%.*}"
      ;;
  esac
done
]])
	curl:make_executable()
	b.env.PATH = `{curl.parent}:{b.env.PATH}`
	b.env.XDG_CACHE_HOME = (b.cwd / "cache").text
end

-- Hackage lacks GHC's boot packages. Any other failure must not drop a package from the lock
local function hackage(b: Build)
	local function revision(status: number): any
		return http.batch(b, { `https://{status}.org/revisions/` }, function(url)
			return lock_hackage.newest_revision(b, url)
		end)[1]
	end
	local absent = revision(404)
	eq("hackage: 404 is no revision", absent.ok and absent.value, nil)
	for _, status in { 429, 503 } do
		local r = revision(status)
		eq(`hackage: {status} is a failure`, r.ok, false)
		eq("it names the url", r.value, `GET https://{status}.org/revisions/ → {status}`)
	end
end

-- Nix ignores keys that it does not know, so a typo in a sources.toml only shows up here
local function whole_tree(b: Build)
	local packages = pipeline.discover(b, b.builder / "../pkgs")
	eq("sources.toml files are found", #packages > 100, true)
end

return function(raw: any)
	local b = cli.host(raw)
	decides(b)
	dates()
	edits(b)
	whole_tree(b)
	fake_curl(b)
	hackage(b)
	extra_keys(b)
	cpython_externals(b)
	describes_patches(b)
	if b.env.out then
		b.path(b.env.out):mkdir()
	end
end
