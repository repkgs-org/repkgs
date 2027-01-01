--!strict
-- Producer for fetch.npmDeps: a package-lock.json whose `resolved` fields point at tarballs in the store.
-- `npm ci --offline` still verifies `integrity` itself
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local locks = require "./locks"
local types = require "../types"

return function(b: types.Build, a: dyn_drv.Args)
	local lock = b.json.decode(dyn_drv.lock(b, a, "package-lock.json"))
	locks.check_version("npmDeps: package-lock.json", lock.lockfileVersion, { 2, 3 })
	local fetched = dyn_drv.fetchurls(b, locks.npm(lock.packages))
	local by_url: { [string]: string } = {}
	for _, f in fetched do
		by_url[f.url] = f.out
	end
	locks.npm_relock(lock.packages, by_url)
	-- `dependencies` duplicates `packages` for npm 6
	local new_lock = b.json.object(lists.filter(b.json.pairs(lock), function(field)
		return field[1] ~= "dependencies"
	end))
	dyn_drv.collect(b, a, "npm-deps", { dyn_drv.json_file(b, "package-lock.json", new_lock) }, dyn_drv.drvs(fetched))
end
