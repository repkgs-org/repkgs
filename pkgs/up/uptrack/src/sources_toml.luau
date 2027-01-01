--!strict
-- Validates and edits sources.toml (docs/uptrack.md). An edit only changes the `hash` lines and [pin], so all
-- other lines keep their formatting and comments
local lists = require "../../../../builder/lists"
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"

local w = strings.words

local insert = table.insert

type Build = types.Build

local sources_toml = {}

local KNOWN: { [string]: { string } } = {
	top = w "upstream source pin watch locks",
	upstream = w "purl allow prerelease every group cpe frozen relocks",
	watch = w "url pattern purl",
	source = w "key url hash unpack name frozen lock_dirs",
	locks = w "go hackage luarocks",
}

export type Source = {
	key: string,
	url: string,
	hash: string?,
	unpack: boolean?,
	name: string?,
	frozen: string?,
	lock_dirs: { string }?,
}
export type Upstream = {
	purl: string?,
	allow: string?,
	prerelease: boolean?,
	every: string?,
	frozen: string?,
	relocks: { string }?,
}
export type Sources = {
	upstream: Upstream,
	source: { Source },
	pin: any, -- a JSON object, in the order of the file
	watch: { url: string?, pattern: string?, purl: string? },
	locks: { [string]: string },
}

local function check_keys(file: types.Path, name: string, object: any)
	local bad = lists.without(lists.keys(object), KNOWN[name])
	if #bad > 0 then
		error(`{file}: unknown {name} keys {table.concat(bad, ", ")}. Known: {table.concat(KNOWN[name], " ")}`, 0)
	end
end

function sources_toml.read(b: Build, file: types.Path): Sources
	local t = b.toml.read(file)
	check_keys(file, "top", t)
	for _, name in w "upstream watch locks" do
		check_keys(file, name, t[name] or {})
	end
	local upstream, source, locks = t.upstream or {}, t.source or {}, t.locks or b.json.object {}
	-- In-tree sources (./src) have no upstream but can still lock dependencies. `frozen = "<reason>"` marks a
	-- dead upstream that is not polled
	if not upstream.purl and not upstream.frozen and (#source > 0 or not next(locks)) then
		error(`{file}: upstream.purl (or frozen) is required`, 0)
	end
	for _, s in source do
		check_keys(file, "source", s)
		-- Without a placeholder, an update would fetch the old file under the new version. `frozen`
		-- on a source marks a file that does not follow the pin, such as a distribution's build for one cpu
		if upstream.purl and not s.frozen and not strings.has(s.url, "{") then
			error(
				`{file}: source {s.key} url has no \{placeholder} (frozen = "reason" if it is not meant to follow the version)`,
				0
			)
		end
	end
	return {
		upstream = upstream,
		source = source,
		pin = t.pin or b.json.object {},
		watch = t.watch or {},
		locks = locks,
	}
end

-- Matches [table] and [[table]]
local function header(line: string): string?
	return line:match "^%s*%[%[?%s*([%w_-]+)%s*%]%]?"
end

local function key_of(lines: { string }): string
	for _, line in lines do
		local key = line:match "^%s*key%s*=%s*[\"']([^\"']*)[\"']"
		if key then
			return key
		end
	end
	return ""
end

local function blank(line: string): boolean
	return line:match "^%s*$" ~= nil
end

-- Blank lines and comments before a header belong to the next table
local function free(line: string): boolean
	return blank(line) or line:match "^%s*#" ~= nil
end

-- Replaces the `hash` line of a [[source]], or appends one
local function with_hash(lines: { string }, hash: string): { string }
	local out = table.clone(lines)
	for i, line in out do
		if line:match "^%s*hash%s*=" then
			out[i] = `hash = "{hash}"{line:match "^[^#]*(%s+#.*)$" or ""}`
			return out
		end
	end
	local at = #out
	while at > 1 and blank(out[at]) do
		at -= 1
	end
	insert(out, at + 1, `hash = "{hash}"`)
	return out
end

-- `hashes` is keyed by source key, and `pin` is a JSON object
function sources_toml.edit(b: Build, text: string, hashes: { [string]: string }, pin: any): string
	local lines = strings.gsub(text, "\n*$", ""):split "\n"
	-- Each block starts at a header. The first one holds the lines before any header
	local blocks: { { name: string?, lines: { string } } } = { { lines = {} } }
	for _, line in lines do
		local name = header(line)
		if name then
			insert(blocks, { name = name, lines = {} })
		end
		insert(blocks[#blocks].lines, line)
	end
	local rendered = `[pin]\n{strings.gsub(b.toml.encode(pin), "\n*$", "")}`
	local pinned = false
	local out: { string } = {}
	for _, block in blocks do
		if block.name == "pin" then
			assert(not pinned, "two [pin] tables")
			pinned = true
			-- Keep blank lines and comments that belong to the next table
			local tail: { string } = {}
			while #block.lines > 1 and free(block.lines[#block.lines]) do
				insert(tail, 1, table.remove(block.lines) :: string)
			end
			insert(out, rendered)
			out = lists.concat(out, tail)
			continue
		end
		local hash = if block.name == "source" then hashes[key_of(block.lines)] else nil
		out = lists.concat(out, if hash then with_hash(block.lines, hash) else block.lines)
	end
	if not pinned then
		out = lists.concat(out, { "", rendered })
	end
	return table.concat(out, "\n") .. "\n"
end

return sources_toml
