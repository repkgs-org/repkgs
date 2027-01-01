--!strict
-- uptrack hook. For tag jdk-25.0.4.1+1, file names contain 25.0.4.1_1 and the URL path escapes + as %2B.
-- Neither matches {version} or {tag}, so add both spellings as extra pin keys
local datasource = require "../../up/uptrack/src/datasource"
local pipeline = require "../../up/uptrack/src/pipeline"
local purl = require "../../up/uptrack/src/purl"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"

local hook: pipeline.Hook = {
	resolve = function(b: types.Build, package: pipeline.Package): { datasource.Candidate }
		local candidates = datasource.versions(b, purl.parse(package.upstream.purl :: string))
		for _, c in candidates do
			local tag = c.tag :: string
			c.version = strings.gsub(tag, "jdk%-", "", 1)
			c.path = strings.gsub(tag, "%+", "%%2B", 1)
			c.file = strings.replace(c.version, "+", "_")
		end
		return candidates
	end,
}

return hook
