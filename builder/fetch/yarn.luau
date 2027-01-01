--!strict
-- Producer for fetch.yarnDeps: the tarballs of a yarn v1 lock as a flat offline mirror directory
local dyn_drv = require "./dyn_drv"
local locks = require "./locks"
local types = require "../types"

return function(b: types.Build, a: dyn_drv.Args)
	dyn_drv.collect_links(b, a, "yarn-deps", locks.yarn(dyn_drv.lock(b, a, "yarn.lock")))
end
