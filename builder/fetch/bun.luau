--!strict
-- Producer for fetch.bunDeps: unpacks the packages of bun.lock into p/<name>@<version>/, listed in index.json
local dyn_drv = require "./dyn_drv"
local strings = require "../strings"
local lists = require "../lists"
local locks = require "./locks"
local types = require "../types"

return function(b: types.Build, a: dyn_drv.Args)
	local text = dyn_drv.lock(b, a, "bun.lock")
	-- bun.lock is JSON with trailing commas, but without comments
	local lock = b.json.decode(strings.gsub(text, ",(%s*[}%]])", "%1"))
	locks.check_version("bunDeps: bun.lock", lock.lockfileVersion, { 0, 1, 2, 3 })
	local fetched = dyn_drv.fetchurls(b, locks.bun(lock.packages))
	local layout = lists.map(fetched, function(p): dyn_drv.Entry
		return { unpack = p.out, to = p.dir }
	end)
	local index = lists.map(fetched, function(p): any
		return b.json.record(p, { "id", "dir" })
	end)
	table.insert(layout, dyn_drv.json_file(b, "index.json", index))
	dyn_drv.collect(b, a, "bun-deps", layout, dyn_drv.drvs(fetched))
end
