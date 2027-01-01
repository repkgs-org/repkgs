--!strict
-- uptrack hook. src/stage0 of a rust release names the exact compiler that builds it, usually the previous
-- release. So rust-bootstrap follows our rust pin and not upstream's latest release
local datasource = require "../../up/uptrack/src/datasource"
local http = require "../../up/uptrack/src/http"
local pipeline = require "../../up/uptrack/src/pipeline"
local types = require "../../../builder/types"

local DAY = 86400

local hook: pipeline.Hook = {
	resolve = function(b: types.Build, package: pipeline.Package): { datasource.Candidate }
		local rust = b.toml.read(package.dir / "../rust/sources.toml").pin.version
		local url = `https://raw.githubusercontent.com/rust-lang/rust/{rust}/src/stage0`
		local r = http.get(b, url, DAY)
		assert(r.status == 200, `GET {url} → {r.status}`)
		local compiler = string.match(`\n{r.body}`, "\ncompiler_version=([^\n]+)")
		assert(compiler, `{url}: no compiler_version`)
		return { { version = compiler } }
	end,
}

return hook
