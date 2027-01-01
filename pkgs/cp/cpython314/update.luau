--!strict
-- uptrack hook. The Windows build compiles zlib-ng, xz and sqlite from source, in the versions that
-- PCbuild/get_externals.bat of the same CPython release lists
local datasource = require "../../up/uptrack/src/datasource"
local http = require "../../up/uptrack/src/http"
local lists = require "../../../builder/lists"
local pipeline = require "../../up/uptrack/src/pipeline"
local purl = require "../../up/uptrack/src/purl"
local types = require "../../../builder/types"
local version = require "../../up/uptrack/src/version"

local DAY = 86400

-- Key in [pin] -> name in get_externals.bat, as a pattern
local EXTERNALS: { [string]: string } = { zlib_ng = "zlib%-ng", xz = "xz", sqlite = "sqlite" }

local hook: pipeline.Hook = {
	resolve = function(b: types.Build, package: pipeline.Package): { datasource.Candidate }
		local all = datasource.versions(b, purl.parse(package.upstream.purl :: string))
		local candidates = lists.filter(all, function(c: datasource.Candidate): boolean
			return not c.prerelease and version.satisfies(c.version, package.upstream.allow)
		end)
		local newest = version.max(lists.map(candidates, function(c): string
			return c.version
		end))
		for _, c in candidates do
			-- uptrack only uses the newest one
			if c.version ~= newest then
				continue
			end
			local url = `https://raw.githubusercontent.com/python/cpython/{c.tag}/PCbuild/get_externals.bat`
			local r = http.get(b, url, DAY)
			assert(r.status == 200, `GET {url} → {r.status}`)
			for key, name in EXTERNALS do
				local found = r.body:match(`set libraries=%%libraries%%%s+{name}%-([%d.]+)`)
				c[key] = assert(found, `{url}: no {name}`)
			end
		end
		return candidates
	end,
}

return hook
