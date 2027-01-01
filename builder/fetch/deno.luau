--!strict
-- First stage of fetch.denoDeps. It fetches npm tarballs, https modules and the _meta.json of each jsr package.
-- The lock has no hashes for jsr modules, only for _meta.json, which lists them. deno_files.luau fetches them
-- in a second stage
local strings = require "../strings"
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local locks = require "./locks"
local npm_registry = require "./npm_registry"
local types = require "../types"
local urls = require "./urls"

local w = strings.words

local insert = table.insert

local JSR = "https://jsr.io"

return function(b: types.Build, a: dyn_drv.Args)
	local lock = b.json.decode(dyn_drv.lock(b, a, "deno.lock"))
	locks.check_version("denoDeps: deno.lock", lock.version, { 4, 5 })
	local tarballs, metas, modules = {}, {}, {}
	for key, package in lock.npm or {} do
		local id = locks.deno_npm_id(key)
		insert(tarballs, {
			name = id.name,
			version = id.version,
			url = npm_registry.tarball_url(id.name, id.version),
			integrity = package.integrity,
			file = `{npm_registry.flat_name(id.name)}-{id.version}.tgz`,
		})
	end
	for key, package in lock.jsr or {} do
		local id = npm_registry.split_id(key)
		insert(metas, {
			name = id.name,
			version = id.version,
			url = `{JSR}/{id.name}/{id.version}_meta.json`,
			file = `jsr-{npm_registry.flat_name(id.name)}-{id.version}_meta.json`,
			sha256 = package.integrity,
		})
	end
	for key, sha256 in lock.remote or {} do
		local url = urls.parse(key)
		insert(modules, { url = key, file = url.host .. url.path, sha256 = sha256 })
	end
	-- The lock has one entry per set of peer dependencies, all with the same tarball
	local npm = dyn_drv.fetchurls(
		b,
		lists.unique(tarballs :: { any }, function(t)
			return t.url
		end)
	)
	local jsr, https = dyn_drv.fetchurls(b, metas), dyn_drv.fetchurls(b, modules)
	b.log("denoDeps", `{#npm} npm, {#jsr} jsr, {#https} https`)

	local function records(fetched: { any }): { any }
		return lists.map(fetched, function(f): any
			return b.json.record(f, w "name version url integrity out drv")
		end)
	end
	local attrs = b.json.object({
		{ "npm", records(npm) },
		{ "jsr", records(jsr) },
		{ "https", records(https) },
	} :: { { any } })
	local inputs = lists.concat(dyn_drv.drvs(npm), dyn_drv.drvs(jsr), dyn_drv.drvs(https))
	dyn_drv.stage(b, a, "deno-deps", "deno_files", attrs, inputs)
end
