--!strict
-- Lists the versions of a package, with one datasource per purl type. A datasource fills in the fields it knows
local http = require "./http"
local lists = require "../../../../builder/lists"
local purl = require "./purl"
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"
local urls = require "../../../../builder/fetch/urls"
local version = require "./version"

local w = strings.words

local insert = table.insert

type Build = types.Build
type Purl = purl.Purl

-- Extra keys from a datasource or resolve hook end up in [pin], where URLs can use them as {key}
export type Candidate = {
	version: string,
	date: string?,
	prerelease: boolean?,
	tag: string?,
	url: string?,
	sha256: string?,
	[string]: any,
}

local datasource = {}

local HOURS = 3600

local function fetch(b: Build, url: string, what: string, max_age: number?): string
	local r = http.get(b, url, max_age)
	if r.status ~= 200 then
		error(`{what}: GET {url} → {r.status}`, 0)
	end
	return r.body
end

local function fetch_json(b: Build, url: string, what: string): any
	return b.json.decode(fetch(b, url, what))
end

-- Uses releases, or tags when the project has no releases. `?releases=N` asks for more than the newest 20, for
-- an older series that still gets releases, such as LLVM 21 beside 22 and 23. 20 is the default because long
-- histories contain tags that are no versions, and some repositories time out at 100
local function github(b: Build, p: Purl): { Candidate }
	local repo = `https://api.github.com/repos/{p.namespace}/{p.name}`
	local releases = lists.filter(
		fetch_json(b, `{repo}/releases?per_page={p.qualifiers.releases or "20"}`, repo),
		function(r: any): boolean
			return not r.draft
		end
	)
	if #releases > 0 then
		return lists.map(releases, function(r): Candidate
			return {
				version = version.from_tag(r.tag_name),
				date = r.published_at,
				prerelease = r.prerelease,
				tag = r.tag_name,
			}
		end)
	end
	return lists.map(fetch_json(b, `{repo}/tags?per_page=100`, repo), function(t: any): Candidate
		return { version = version.from_tag(t.name), tag = t.name }
	end)
end

-- pkg:gitlab/<ns>/<name>[?repository_url=https://gitlab.example.org]
local function gitlab(b: Build, p: Purl): { Candidate }
	local host = p.qualifiers.repository_url or "https://gitlab.com"
	local id = urls.escape(`{p.namespace}/{p.name}`, "[^%w_.~-]")
	local tags = fetch_json(b, `{host}/api/v4/projects/{id}/repository/tags?per_page=100`, p.name)
	return lists.map(tags, function(t: any): Candidate
		return { version = version.from_tag(t.name), date = t.commit and t.commit.created_at, tag = t.name }
	end)
end

local function pypi(b: Build, p: Purl): { Candidate }
	local out: { Candidate } = {}
	for v, all in fetch_json(b, `https://pypi.org/pypi/{p.name}/json`, p.name).releases do
		local files = lists.filter(all, function(f: any): boolean
			return not f.yanked
		end)
		if #files == 0 then
			continue
		end
		local c: Candidate = { version = v, date = files[1].upload_time_iso_8601 }
		for _, f in files do
			if f.packagetype == "sdist" then
				c.url, c.sha256 = f.url, f.digests and f.digests.sha256
				break
			end
		end
		insert(out, c)
	end
	return out
end

local function crates(b: Build, p: Purl): { Candidate }
	local all = fetch_json(b, `https://crates.io/api/v1/crates/{p.name}/versions`, p.name).versions
	local kept = lists.filter(all, function(v: any): boolean
		return not v.yanked
	end)
	return lists.map(kept, function(v): Candidate
		return { version = v.num, date = v.created_at }
	end)
end

local function npm(b: Build, p: Purl): { Candidate }
	local name = if p.namespace == "" then p.name else `{p.namespace}/{p.name}`
	local doc = fetch_json(b, `https://registry.npmjs.org/{strings.replace(name, "/", "%2f")}`, name)
	local out: { Candidate } = {}
	for v in doc.versions do
		insert(out, { version = v, date = doc.time[v] } :: Candidate)
	end
	return out
end

local function hackage(b: Build, p: Purl): { Candidate }
	local versions = fetch_json(b, `https://hackage.haskell.org/package/{p.name}/preferred`, p.name)
	return lists.map(versions["normal-version"], function(v: string): Candidate
		return { version = v }
	end)
end

-- Finds versions in names like <name>-<version>.tar.xz, at the start of a link or path
local ARCHIVES = w ".tar.xz .tar.lz .tar.bz2 .tar.gz .tar.zst .zip .tgz"
local function archives(line: string, name: string): { string }
	local out: { string } = {}
	local at = 1
	while true do
		local from, to = line:find(`{name}-`, at, true)
		if not from or not to then
			return out
		end
		at = to + 1
		local before = line:sub(from - 1, from - 1)
		local run = line:match("^%d[0-9a-z.]*", at)
		if run and (from == 1 or strings.has('/">', before)) then
			local stop: number? = nil
			for _, extension in ARCHIVES do
				local found = run:find(extension, 1, true)
				stop = if found and (not stop or found < stop) then found else stop
			end
			if stop then
				insert(out, run:sub(1, stop - 1))
			end
		end
	end
end

-- Splits a page into lines, so that a version and its date can be matched on the same line. JSON indexes may be
-- a single long line or have the date on another line, so there each entry of the top-level array or object
-- counts as a line
local function page_lines(b: Build, text: string): { string }
	local ok, value = pcall(b.json.decode, text)
	if not ok or type(value) ~= "table" then
		return strings.lines(text)
	end
	local out: { string } = {}
	local function add(v: any, depth: number)
		local object = type(v) == "table" and getmetatable(v) ~= nil
		if object and depth == 0 then
			for _, item in v do
				add(item, 1)
			end
		elseif type(v) == "table" and not object then
			for _, item in v do
				add(item, depth)
			end
		else
			insert(out, b.json.encode(v))
		end
	end
	add(value, 0)
	return out
end

-- Reads a directory index or download page. `pattern` is a Luau pattern that captures the version, by default
-- links to archives of `name` count. The date comes from the same line, if there is one
local function listing(b: Build, url: string, name: string, pattern: string?): { Candidate }
	local out: { Candidate } = {}
	for _, line in page_lines(b, fetch(b, url, name, 6 * HOURS)) do
		local found: { string } = {}
		if pattern then
			-- One entry can hold all versions of a package (cache.json on download.gnome.org)
			for v in line:gmatch(pattern) do
				insert(found, v)
			end
		else
			found = archives(line, name)
		end
		local date = if #found > 0 then line:match "%d%d%d%d%-%d%d%-%d%d" else nil
		for _, v in found do
			local c: Candidate = { version = v, date = date }
			insert(out, c)
		end
	end
	return lists.unique(out, function(c)
		return c.version
	end)
end

-- pkg:visualstudio/<major>: the release channel names the current VisualStudio.vsman. The version does not
-- determine its URL, so [pin] also records the part after download/pr/ as `pr`
local function visualstudio(b: Build, p: Purl): { Candidate }
	local channel = fetch_json(b, `https://aka.ms/vs/{p.name}/release/channel`, "visualstudio channel")
	for _, item in channel.channelItems do
		if item.type == "Manifest" then
			local pr = string.match(item.payloads[1].url, "/download/pr/(.+)/[^/]+$")
			return { { version = item.version, pr = assert(pr, `visualstudio: {item.payloads[1].url}`) } }
		end
	end
	error("visualstudio: no Manifest in the channel", 0)
end

-- pkg:applesdk/CLTools_macOSNMOS_SDK: every product in Apple's software update catalog that ships that package.
-- The version is the Command Line Tools release from the .pkm metadata. It does not determine the URL either,
-- so [pin] also records the part after content/downloads/ as `path`
local SUCATALOG =
	"https://swscan.apple.com/content/catalogs/others/index-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog"

local function applesdk(b: Build, p: Purl): { Candidate }
	local paths: { string } = {}
	local catalog = fetch(b, SUCATALOG, "apple sucatalog", 12 * HOURS)
	for path, name in
		catalog:gmatch "<string>https://swcdn%.apple%.com/content/downloads/([^<]+)/([^/<]+)%.pkg</string>"
	do
		if name == p.name then
			insert(paths, path)
		end
	end
	local out: { Candidate } = {}
	for _, path in lists.unique(paths) do
		local url = `https://swdist.apple.com/content/downloads/{path}/{p.name}.pkm`
		local v = string.match(fetch(b, url, p.name, 12 * HOURS), 'pkg%-info[^>]* version="(%d+%.%d+)[.%d]*"')
		if v then
			insert(out, { version = v, path = path } :: Candidate)
		end
	end
	return out
end

local SOURCES: { [string]: (b: Build, p: Purl) -> { Candidate } } = {
	github = github,
	gitlab = gitlab,
	pypi = pypi,
	cargo = crates,
	npm = npm,
	hackage = hackage,
	gnu = function(b, p)
		return listing(b, `https://ftp.gnu.org/gnu/{p.name}/`, p.name)
	end,
	-- pkg:generic/<name>?url=…, or `url` and `pattern` from [watch]
	generic = function(b, p)
		if not p.qualifiers.url then
			error(`pkg:generic/{p.name} needs ?url= or [watch] url`, 0)
		end
		return listing(b, p.qualifiers.url, p.name, p.qualifiers.pattern)
	end,
	visualstudio = visualstudio,
	applesdk = applesdk,
}

function datasource.versions(b: Build, p: Purl): { Candidate }
	local source = SOURCES[p.type]
	if not source then
		error(`no datasource for purl type {p.type}`, 0)
	end
	return lists.filter(source(b, p), function(c: Candidate): boolean
		c.prerelease = c.prerelease or version.is_prerelease(c.version)
		-- Moving tags such as elixir's v1.21-latest are no versions
		local last = string.lower(c.version:match "%a*$" or "")
		return c.version:match "^%d" ~= nil
			and not lists.any(w "latest nightly snapshot", function(word: string)
				return strings.ends(last, word)
			end)
	end)
end

return datasource
