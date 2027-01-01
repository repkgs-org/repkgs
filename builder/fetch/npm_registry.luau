--!strict
-- Package names and tarball URLs of the npm registry
local strings = require "../strings"

local npm_registry = {}

local REGISTRY = "https://registry.npmjs.org"

-- "@scope/name@1.2.3" or "name@1.2.3"
function npm_registry.split_id(id: string): { name: string, version: string }
	local name, version = id:match "^(.+)@([^@]*)$"
	assert(name and version, `no version in the package id "{id}"`)
	return { name = name, version = version }
end

-- The file name of a scoped package omits the scope. `registry` defaults to registry.npmjs.org
function npm_registry.tarball_url(name: string, version: string, registry: string?): string
	local base = if registry and registry ~= "" then strings.gsub(registry, "/+$", "") else REGISTRY
	return `{base}/{name}/-/{strings.basename(name)}-{version}.tgz`
end

-- "@scope/name" -> "@scope+name", for use as a single path component
function npm_registry.flat_name(name: string): string
	return strings.gsub(name, "/", "+", 1)
end

return npm_registry
