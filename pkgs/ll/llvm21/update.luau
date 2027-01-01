--!strict
-- uptrack hook. zig decides the LLVM major: its cmake/Findllvm.cmake says "expected LLVM <N>.x", so only offer
-- releases of that major
local datasource = require "../../up/uptrack/src/datasource"
local http = require "../../up/uptrack/src/http"
local lists = require "../../../builder/lists"
local pipeline = require "../../up/uptrack/src/pipeline"
local purl = require "../../up/uptrack/src/purl"
local types = require "../../../builder/types"

local DAY = 86400

local hook: pipeline.Hook = {
	resolve = function(b: types.Build, package: pipeline.Package): { datasource.Candidate }
		local zig = b.toml.read(package.dir / "../../zi/zig/sources.toml").pin.version
		local url = `https://codeberg.org/ziglang/zig/raw/tag/{zig}/cmake/Findllvm.cmake`
		local r = http.get(b, url, DAY)
		assert(r.status == 200, `GET {url} → {r.status}`)
		local major = r.body:match "expected LLVM (%d+)%.x"
		assert(major, `{url}: no "expected LLVM <N>.x"`)
		local p = purl.parse(package.upstream.purl :: string)
		p.qualifiers.releases = "100"
		return lists.filter(datasource.versions(b, p), function(c: datasource.Candidate): boolean
			return c.version:match "^%d+" == major
		end)
	end,
}

return hook
