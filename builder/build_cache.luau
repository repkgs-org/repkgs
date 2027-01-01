--!strict
-- Caches configure results and compiler cache directories in jigd. Keys come from the inputs instead of the
-- derivation, so entries survive recipe edits that do not touch those inputs
local lists = require "./lists"
local types = require "./types"

type Build = types.Build
type Path = types.Path

local build_cache = {}

-- `files` are the scripts whose results are cached, `args` their command line (autoconf rejects a config.cache
-- made with other CFLAGS). The key always covers the store paths visible to the build and the cc flags jig
-- injects. It covers $out too, because configure records the prefix, unless `no_out` is set. nix/config.site is
-- not part of the key
function build_cache.key(b: Build, kind: string, files: { Path }, args: { string }?, no_out: boolean?): string
	local texts = lists.map(files, tostring)
	table.sort(texts)
	local cc = {}
	for _, flags in b.json.decode(b.env.PKGS_CC) do
		table.insert(cc, flags)
	end
	local id = b.json.object({
		{ "files", lists.map(texts, function(f: string)
			return b.path(f):hash()
		end) },
		{ "args", args or {} },
		{ "roots", lists.map(b.roots, tostring) },
		{ "cc", cc },
		{ "out", if no_out then nil else b.out.text },
	} :: { { any } })
	return `build1/{kind}/{b.hash(b.json.encode(id))}`
end

-- For a compiler's own cache while it builds the package. Source and patches are store paths, so they identify
-- the content. `args` is for everything the recipe decides, such as flags
function build_cache.source_key(b: Build, kind: string, args: { string }, no_out: boolean?): string
	local attrs = b.json.read(b.env.NIX_ATTRS_JSON_FILE)
	return build_cache.key(b, `{kind}/{b.path(attrs.src).name}`, lists.map(attrs.patches, b.path), args, no_out)
end

-- Returns false when there is no entry or no daemon
function build_cache.restore(b: Build, key: string, file: Path): boolean
	return b.cache and b.try({ "jig cache get ? ?", key, file }).code == 0
end

-- Best effort, because a build must not fail when the daemon goes away
function build_cache.store(b: Build, key: string, file: Path)
	if b.cache and file:exists() and b.try({ "jig cache put ? ?", key, file }).code ~= 0 then
		b.log("build-cache", `put {key} failed`)
	end
end

function build_cache.restore_dir(b: Build, key: string, dir: Path): boolean
	return b.cache and b.try({ "jig cache get-dir ? ?", key, dir }).code == 0
end

function build_cache.store_dir(b: Build, key: string, dir: Path)
	if b.cache and dir:exists() then
		b.run { "jig cache put-dir ? ?", key, dir }
	end
end

return build_cache
