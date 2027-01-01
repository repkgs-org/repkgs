--!strict
-- Producer for fetch.gems: vendor/cache/*.gem and Gemfile.lock, as `bundle install --local` expects them.
-- The hashes come from the CHECKSUMS section, which Bundler >= 2.6 writes with `bundle lock --add-checksums`
local dyn_drv = require "./dyn_drv"
local locks = require "./locks"
local types = require "../types"

local RUBYGEMS = "https://rubygems.org/gems"

return function(b: types.Build, a: dyn_drv.Args)
	local lock = dyn_drv.lock(b, a, "Gemfile.lock")
	-- Bundler picks the platform gem when both variants are cached. Gems for other platforms are skipped
	local platforms = { "", a.gemPlatform, `{a.gemPlatform}-gnu` }
	local rows: { dyn_drv.Row } = {}
	for _, gem in locks.gems(lock) do
		if table.find(platforms, gem.platform) then
			local platform = if gem.platform == "" then "" else `-{gem.platform}`
			local file = `{gem.name}-{gem.version}{platform}.gem`
			table.insert(
				rows,
				{ to = `vendor/cache/{file}`, file = file, url = `{RUBYGEMS}/{file}`, sha256 = gem.sha256 }
			)
		end
	end
	dyn_drv.collect_links(b, a, "gems", rows, { { write = lock, to = "Gemfile.lock" } })
end
