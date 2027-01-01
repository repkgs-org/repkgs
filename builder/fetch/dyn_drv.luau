--!strict
-- Helpers for producers, which run under builder-rpc-v0 and write derivations with `jig nix-store` instead of
-- downloading anything themselves
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

local w = strings.words

type Build = types.Build

-- Attributes of the producer's derivation, which arrive as environment variables
export type Args = { [string]: string }

-- One path in an output. `to` is relative to the output, and exactly one of the others says what goes there:
--   link: symlink to this store file
--   unpack: tarball to extract into `to`, without its top-level directory
--   write: literal content
--   copy: store file to copy, with the text `append` at the end (deno's cache format)
export type Entry = { link: string?, unpack: string?, write: string?, copy: string?, append: string?, to: string }

-- A file to download, verified by `integrity` (SRI) or `sha256` (hex). `file` becomes the store name after
-- replacing invalid characters, `to` is the path in the output
export type Row = { to: string, file: string, url: string, integrity: string?, sha256: string? }

-- `producer` replaces layout.luau for outputs that need more than a layout, and gets `attrs` ({{key, value}…})
-- as extra structured attributes. `srcs` are store paths in the layout that no derivation builds
export type CollectOptions = { producer: string?, attrs: { { any } }?, srcs: { string }? }

local dyn_drv = {}

-- An integrity field can hold several hashes ("sha512-<base64> sha1-…"). Uses the first
local function parse_sri(integrity: string): { algo: string, hex: string, sri: string }
	local sri = strings.words(integrity)[1] or ""
	local algo, base64 = sri:match "^([^-]*)%-(.*)$"
	assert(algo and base64, `no SRI hash: "{integrity}"`)
	return { algo = algo, hex = strings.hex(strings.base64_decode(base64)), sri = sri }
end

local function store_name(file: string): string
	local name = strings.gsub(file, "[\xC2-\xF4][\x80-\xBF]*", "_") -- one per UTF-8 character, not per byte
	name = strings.gsub(name, "[^%w+._?=-]", "_")
	return strings.gsub(name, "^%.", "_")
end

-- Reads `lockFile` if the caller passes one, otherwise `name` from the source
function dyn_drv.lock(b: Build, a: Args, name: string): string
	local own = a.lockFile or ""
	local file = if own == "" then b.path(a.source) / (a.root or ".") / name else b.path(own)
	return file:read()
end

-- Creates one builtin:fetchurl derivation per row, all in one jig call. Rows need the fields of Row except
-- `to`, and are returned with `drv` and `out` added
function dyn_drv.fetchurls(b: Build, rows: { any }): { any }
	if #rows == 0 then
		return {}
	end
	local request = lists.map(rows, function(row): any
		local hash
		if row.integrity then
			hash = parse_sri(row.integrity)
		else
			assert(row.sha256, `no hash for {row.url}`)
			hash = { algo = "sha256", hex = row.sha256:lower(), sri = row.sha256 }
		end
		local r = { name = store_name(row.file), url = row.url, algo = hash.algo, hex = hash.hex, sri = hash.sri }
		return b.json.record(r, w "name url algo hex sri")
	end)
	local made = b.json.decode(b.output { "jig nix-store fetchurls", input = b.json.encode(request) })
	assert(#made == #rows, `jig nix-store fetchurls: {#made} derivations for {#rows} files`)
	local out = {}
	for i, row in rows do
		out[i] = table.clone(row)
		out[i].drv, out[i].out = made[i].drv, made[i].out
	end
	return out
end

function dyn_drv.drvs(made: { any }): { string }
	return lists.map(made, function(m): string
		return m.drv
	end)
end

function dyn_drv.layout(b: Build, layout: { Entry }): { any }
	return lists.map(layout, function(e): any
		return b.json.record(e, w "link unpack write copy append to")
	end)
end

function dyn_drv.json_file(b: Build, to: string, value: any): Entry
	return { write = b.json.encode(value, 2), to = to }
end

-- Submits a derivation that runs a producer, with the same command line as in nix/fetch.nix. `srcs` are plain
-- store paths, `inputs` are .drv paths whose `out` is needed
local function submit(
	b: Build,
	a: Args,
	name: string,
	producer: string,
	mode: string,
	env: { { any } },
	srcs: { string },
	inputs: { string }
): string
	srcs = lists.concat({ a.seed, a.luau, b.builder.text }, srcs)
	local derivation = b.json.object({
		{ "name", name },
		{ "system", a.system },
		{ "builder", `{a.luau}/bin/luau-host` },
		{ "args", { `{b.builder}/fetch/main.luau`, producer, b.builder.text } },
		{ "outputs", b.json.object { { "out", b.json.object { { "hashAlgo", mode } } } } },
		{
			"inputDrvs",
			b.json.object(lists.map(inputs, function(drv): { any }
				return { drv, { "out" } }
			end)),
		},
		{ "inputSrcs", srcs },
		{ "env", b.json.object(env) },
	} :: { { any } })
	local refs = lists.concat(srcs, inputs)
	local drv = b.output { "jig nix-store add-drv ?.drv ?", name, refs, input = b.json.encode(derivation) }
	b.run { "jig nix-store submit ? out", drv }
	return drv
end

-- Submits a second producer that runs once `inputs` (.drv paths) are built, for locks whose hashes only cover
-- metadata that lists the real files. It finds `attrs` in the JSON file named by $stage_attrs. Because its
-- result is a derivation again, nix/fetch.nix needs one more outputOf (twoStage)
function dyn_drv.stage(b: Build, a: Args, name: string, producer: string, attrs: any, inputs: { string })
	local file = b.output { "jig nix-store add-text ?-attrs.json", name, input = b.json.encode(attrs) }
	local env = {
		{ "name", `{name}.drv` },
		{ "system", a.system },
		{ "seed", a.seed },
		{ "luau", a.luau },
		{ "jig", a.jig },
		{ "PATH", b.env.PATH },
		{ "stage_attrs", file },
		{ "requiredSystemFeatures", "builder-rpc-v0" },
		{ "preferLocalBuild", "1" },
		{ "outputHashMode", "text" },
		{ "outputHashAlgo", "sha256" },
	} :: { { any } }
	local drv = submit(b, a, `{name}.drv`, producer, "text:sha256", env, { a.jig, file }, inputs)
	b.log(name, `second stage after {#inputs} inputs -> {drv}`)
end

-- Submits the floating content-addressed derivation that builds the final output from `layout`. `inputs` are
-- the .drv paths of everything the layout refers to
function dyn_drv.collect(
	b: Build,
	a: Args,
	name: string,
	layout: { Entry },
	inputs: { string },
	options: CollectOptions?
)
	local o: CollectOptions = options or {}
	local attrs = lists.concat(
		{
			{ "name", name },
			{ "system", a.system },
			{ "outputs", { "out" } },
			{ "seed", a.seed },
			{ "layout", dyn_drv.layout(b, layout) },
		} :: { { any } },
		o.attrs or {}
	)
	local env = { { "__json", b.json.encode(b.json.object(attrs)) } } :: { { any } }
	local drv = submit(b, a, name, o.producer or "layout", "r:sha256", env, o.srcs or {}, inputs)
	b.log(name, `{#layout} entries, {#inputs} inputs -> {drv}`)
end

-- Downloads `rows`, links each one at its `to`, and adds the entries of `more`
function dyn_drv.collect_links(b: Build, a: Args, name: string, rows: { Row }, more: { Entry }?)
	local fetched = dyn_drv.fetchurls(b, rows)
	local layout = lists.map(fetched, function(f): Entry
		return { link = f.out, to = f.to }
	end)
	dyn_drv.collect(b, a, name, lists.concat(layout, more or {}), dyn_drv.drvs(fetched))
end

return dyn_drv
