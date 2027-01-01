--!strict
-- Builds zig with its cache directory saved in jigd, because zig has no cache protocol that jig could speak. Its
-- manifests use paths relative to the lib directory, project root and cache root, so the cache stays valid in
-- another sandbox
local build_cache = require "@builder/build_cache"
local cmake = require "@builder/systems/cmake"
local types = require "@builder/types"

type Build = types.Build

local zig = {}

-- zig2 compiles stage3 in one process that can print nothing for more than 40 minutes, and some build farms stop a
-- build after an hour of silence. The lines end after 3 hours, so that a hanging compiler is still stopped
local function watch(b: Build, compiling: () -> boolean)
	local waited = 0
	while compiling() do
		b.sleep(5)
		waited += 5
		if waited % 300 == 0 and waited <= 3 * 3600 then
			b.log("zig", `still compiling after {waited // 60}min`)
		end
	end
end

function zig.build(b: Build)
	local cache = b.path(b.env.ZIG_GLOBAL_CACHE_DIR)
	-- zig hashes its arguments into each entry, so the key does not need them
	local key = build_cache.source_key(b, "zig-cache", {})
	b.log("zig-cache", if build_cache.restore_dir(b, key, cache) then "restored" else "cold")

	local compiling = true
	b.par({ "compile", "watch" }, function(job): boolean
		if job == "watch" then
			watch(b, function()
				return compiling
			end)
			return true
		end
		local ok, message = pcall(cmake.build, b)
		compiling = false -- also after a failure, or `watch` would never end
		return ok or error(message, 0)
	end, 2)

	build_cache.store_dir(b, key, cache)
end

return zig
