--!strict
-- Producer for fetch.pnpmDeps: the tarballs of pnpm-lock.yaml as a file:// registry in registry/
local dyn_drv = require "./dyn_drv"
local locks = require "./locks"
local types = require "../types"

return function(b: types.Build, a: dyn_drv.Args)
	local lock = b.yaml.decode(dyn_drv.lock(b, a, "pnpm-lock.yaml"))
	dyn_drv.collect_links(b, a, "pnpm-deps", locks.pnpm(lock))
end
