--!strict
-- Second stage of fetch.denoDeps: fetches the jsr modules listed in the _meta.json files and lays out $DENO_DIR
local dyn_drv = require "./dyn_drv"
local strings = require "../strings"
local lists = require "../lists"
local types = require "../types"
local urls = require "./urls"

type Build = types.Build

local JSR = "https://jsr.io"

local CONTENT_TYPES: { [string]: string } = {
	js = "text/javascript",
	mjs = "text/javascript",
	cjs = "text/javascript",
	jsx = "text/jsx",
	tsx = "text/tsx",
	json = "application/json",
	wasm = "application/wasm",
}

-- Deno picks the loader by content type, which the lock does not record
local function content_type(url: string): string
	local extension = string.match(strings.basename(urls.parse(url).path), "^.+%.([^.]*)$")
	return CONTENT_TYPES[extension or ""] or "text/typescript"
end

-- Path in deno's global cache: remote/<scheme>/<host>[_PORT<n>]/<sha256 of path?query>
local function cache_path(b: Build, url: string): string
	local u = urls.parse(url)
	local query = if u.query == "" then "" else `?{u.query}`
	local port = if u.port == "" then "" else `_PORT{u.port}`
	return `remote/{u.scheme}/{u.host}{port}/{b.hash(u.path .. query)}`
end

-- Deno stores the response headers and the URL in a comment at the end of each cached file
local function trailer(b: Build, url: string, kind: string): string
	local headers = b.json.object { { "content-type", kind } }
	local metadata = b.json.object({ { "headers", headers }, { "url", url } } :: { { any } })
	return `\n// denoCacheMetadata={b.json.encode(metadata)}`
end

local function cached(b: Build, file: string, url: string, kind: string): dyn_drv.Entry
	return { copy = file, append = trailer(b, url, kind), to = cache_path(b, url) }
end

-- Only files in the module graph that jsr computed when the package was published. The manifest also lists
-- tests, docs and CI files
local function jsr_modules(b: Build, p: any): { { file: string, url: string, sha256: string } }
	local meta = b.json.read(p.out)
	local graph = meta.moduleGraph2 or meta.moduleGraph1 or {}
	local modules = {}
	for path, file in meta.manifest do
		if graph[path] ~= nil then
			table.insert(modules, {
				file = `jsr-{p.name}-{p.version}{path}`,
				url = `{JSR}/{p.name}/{p.version}{path}`,
				sha256 = strings.gsub(file.checksum, "sha256%-", "", 1),
			})
		end
	end
	return modules
end

local function by_name(packages: { any }): { { key: string, items: { any } } }
	return lists.group(packages, function(p)
		return p.name
	end)
end

-- A registry.json with only the locked versions. Deno asks the registry for more unless the packument is marked
-- "full" and has dist.tarball
local function npm_cache(b: Build, npm: { any }): { dyn_drv.Entry }
	local root = "npm/registry.npmjs.org"
	local tarballs = lists.map(npm, function(v): dyn_drv.Entry
		return { unpack = v.out, to = `{root}/{v.name}/{v.version}` }
	end)
	local registries = lists.map(by_name(npm), function(package)
		local versions = lists.map(package.items, function(v): { any }
			local about = b.json.object {
				{ "version", v.version },
				{ "dependencies", b.json.object {} },
				{ "dist", b.json.object { { "tarball", v.url }, { "integrity", v.integrity } } },
			}
			return { v.version, about }
		end)
		local registry = b.json.object {
			{ "name", package.key },
			{ "dist-tags", b.json.object {} },
			{ "_deno.packumentFormat", "full" },
			{ "versions", b.json.object(versions) },
		}
		return dyn_drv.json_file(b, `{root}/{package.key}/registry.json`, registry)
	end)
	return lists.concat(tarballs, registries)
end

return function(b: Build, a: dyn_drv.Args)
	local fetched = b.json.read(a.stage_attrs)
	local listed = {}
	for _, p in fetched.jsr do
		listed = lists.concat(listed, jsr_modules(b, p))
	end
	local modules = dyn_drv.fetchurls(b, listed)
	b.log("denoDeps", `{#modules} jsr modules`)

	local remote = lists.concat(
		lists.map(modules, function(m)
			return cached(b, m.out, m.url, content_type(m.url))
		end),
		lists.map(fetched.https, function(m: any)
			return cached(b, m.out, m.url, content_type(m.url))
		end),
		lists.map(fetched.jsr, function(p: any)
			return cached(b, p.out, p.url, "application/json")
		end)
	)
	local version_lists = lists.map(by_name(fetched.jsr), function(package): dyn_drv.Entry
		local url = `{JSR}/{package.key}/meta.json`
		local versions = b.json.object(lists.map(package.items, function(v): { any }
			return { v.version, b.json.object {} }
		end))
		local text = b.json.encode(b.json.object { { "versions", versions } })
		return { write = text .. trailer(b, url, "application/json"), to = cache_path(b, url) }
	end)
	dyn_drv.collect(
		b,
		a,
		"deno-deps",
		lists.concat(remote, version_lists, npm_cache(b, fetched.npm)),
		-- The layout also links files from the first stage
		lists.concat(
			dyn_drv.drvs(modules),
			dyn_drv.drvs(fetched.npm),
			dyn_drv.drvs(fetched.jsr),
			dyn_drv.drvs(fetched.https)
		)
	)
end
