--!strict
-- HTTP GET with curl and a cache in $XDG_CACHE_HOME/uptrack/, one JSON file per URL. Old entries are
-- revalidated with their etag, because GitHub does not count 304 answers against the rate limit
local cli = require "../../../../tools/cli"
local clock = require "./clock"
local lists = require "../../../../builder/lists"
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"
local urls = require "../../../../builder/fetch/urls"

local w = strings.words

type Build = types.Build
type Path = types.Path

export type Response = { status: number, body: string }
type Cached = { etag: string?, last_modified: string?, fetched: number, body: string }

local http = {}

local MINUTES = 60

local function cache_file(b: Build, url: string): Path
	local cache = b.env.XDG_CACHE_HOME or `{b.env.HOME}/.cache`
	return b.path(cache) / "uptrack" / b.hash(url)
end

local function cached(b: Build, url: string): Cached?
	local file = cache_file(b, url)
	local entry = if file:exists() then b.json.read(file) else nil
	-- Older versions of uptrack stored other formats under the same name
	return if entry and type(entry.fetched) == "number" then entry else nil
end

local function store(b: Build, url: string, entry: Cached)
	local file = cache_file(b, url)
	file:write(b.json.encode(b.json.record(entry, w "etag last_modified fetched body")))
end

local token: string? | false = nil
-- Uses $GITHUB_TOKEN or the login of `gh`. Without a token GitHub allows only 60 requests per hour
local function github_token(b: Build): string | false
	if token == nil then
		local r = if not b.env.GITHUB_TOKEN and b.which "gh" then b.try "gh auth token" else nil
		token = b.env.GITHUB_TOKEN or (if r and r.code == 0 then strings.words(r.out)[1] else nil) or false
	end
	return token :: string | false
end

local function quoted(text: string): string
	return `"{strings.replace(strings.replace(text, "\\", "\\\\"), '"', '\\"')}"`
end

-- One transfer in a curl config file. The token must not appear in the arguments, where other users can see it
local function transfer(b: Build, index: number, url: string, old: Cached?, body: Path, anonymous: boolean): string
	local lines = { `url = {quoted(url)}`, `output = {quoted(body.text)}` }
	local function header(text: string)
		table.insert(lines, `header = {quoted(text)}`)
	end
	-- Hackage serves HTML unless asked for JSON. github.com (not the API) answers 406 to requests for JSON only
	header "Accept: application/json, */*;q=0.5"
	if urls.parse(url).host == "api.github.com" and not anonymous then
		local t = github_token(b)
		if t then
			header(`Authorization: Bearer {t}`)
		end
	end
	if old and old.etag then
		header(`If-None-Match: {old.etag}`)
	end
	if old and old.last_modified then
		header(`If-Modified-Since: {old.last_modified}`)
	end
	local out = [[write-out = "@\t%{http_code}\t%header{etag}\t%header{last-modified}\t%{errormsg}\n"]]
	return table.concat(lines, "\n")
		.. "\nlocation\ncompressed\nuser-agent = uptrack\nconnect-timeout = 30\nmax-time = 600\nretry = 2\n"
		.. strings.replace(out, "@", tostring(index))
		.. "\n"
end

type Answer = { status: number, etag: string?, last_modified: string?, body: string }

-- Returns the answer for each URL, or an error message when there was none
local function transfers(
	b: Build,
	wanted: { string },
	conditional: boolean,
	anonymous: boolean
): { [string]: Answer | string }
	return cli.with_temp_dir(b, function(top): { [string]: Answer | string }
		local config: { string } = {}
		for i, url in wanted do
			config[i] = transfer(b, i, url, if conditional then cached(b, url) else nil, top / tostring(i), anonymous)
		end
		local r =
			b.try { "curl --silent --parallel --parallel-max 8 --config -", input = table.concat(config, "next\n") }
		local out: { [string]: Answer | string } = {}
		for _, url in wanted do
			out[url] = if r.err == "" then `curl: exit code {r.code}` else r.err
		end
		for _, line in strings.lines(r.out) do
			local index, code, etag, last_modified, message = table.unpack(line:split "\t")
			local i, status = tonumber(index), tonumber(code)
			if not i or not status then
				continue
			elseif status == 0 then
				out[wanted[i]] = message
				continue
			end
			local body = top / tostring(i)
			out[wanted[i]] = {
				status = status,
				etag = if etag ~= "" then etag else nil,
				last_modified = if last_modified ~= "" then last_modified else nil,
				body = if body:exists() then body:read() else "",
			}
		end
		return out
	end)
end

-- Failures are kept for the rest of the run, so that each URL is only tried once
local failed: { [string]: string } = {}
local refused: { [string]: Response } = {}

local function download(b: Build, wanted: { string })
	local answers = transfers(b, wanted, true, false)
	-- Organisations with SAML enforcement reject tokens that they have not authorised, but public data is still
	-- available anonymously
	local anonymous = lists.filter(wanted, function(url)
		local a = answers[url]
		return type(a) == "table" and a.status == 403 and strings.has(a.body, "SAML")
	end)
	if #anonymous > 0 then
		for url, a in transfers(b, anonymous, false, true) do
			answers[url] = a
		end
	end
	for url, a in answers do
		if type(a) == "string" then
			failed[url] = a
		elseif a.status == 304 then
			local old = cached(b, url)
			assert(old, `GET {url}: 304 without a cached answer`)
			old.fetched = clock.now(b)
			store(b, url, old)
		elseif a.status >= 400 then
			refused[url] = { status = a.status, body = a.body }
		else
			store(b, url, {
				etag = a.etag,
				last_modified = a.last_modified,
				fetched = clock.now(b),
				body = a.body,
			})
		end
	end
end

-- Returns the cached answer if it is newer than `max_age` seconds, or the refusal from this run. nil means that
-- the URL has to be requested
local function known(b: Build, url: string, max_age: number): Response?
	if failed[url] then
		error(`GET {url}: {failed[url]}`, 0)
	elseif refused[url] then
		return refused[url]
	end
	local entry = cached(b, url)
	return if entry and clock.now(b) - entry.fetched < max_age then { status = 200, body = entry.body } else nil
end

-- Set while `batch` runs, to the URLs that its functions still need
local waiting: { string }? = nil
local WAIT = table.freeze {}

-- Answers younger than `max_age` seconds (default: 10 minutes) come from the cache without revalidation
function http.get(b: Build, url: string, max_age: number?): Response
	local response = known(b, url, max_age or 10 * MINUTES)
	if response then
		return response
	elseif waiting then
		table.insert(waiting, url)
		error(WAIT, 0)
	end
	download(b, { url })
	-- The answer was just fetched, so accept it whatever `max_age` is
	return known(b, url, math.huge) :: Response
end

-- Calls `f` for each item and runs the requests of all of them in parallel. When an answer is missing, `f` is
-- aborted and later called again from the start, so it must not do anything except call `http.get` and compute.
-- Returns the result or error for each item
function http.batch<A, B>(b: Build, items: { A }, f: (A) -> B): { { ok: boolean, value: any } }
	local out: { { ok: boolean, value: any } } = {}
	while true do
		waiting = {}
		for i, item in items do
			if not out[i] then
				local ok, value = pcall(f, item)
				if ok or value ~= WAIT then
					out[i] = { ok = ok, value = value }
				end
			end
		end
		local wanted = lists.unique(waiting :: { string })
		waiting = nil
		if #wanted == 0 then
			return out
		end
		download(b, wanted)
	end
end

return http
