--!strict
-- Producer for fetch.cargoVendor: turns Cargo.lock into the directory that cargo reads as a vendored source
local crates = require "./crates"
local dyn_drv = require "./dyn_drv"
local types = require "../types"

return function(b: types.Build, a: dyn_drv.Args)
	local v = crates.vendor(b, dyn_drv.lock(b, a, "Cargo.lock"), "")
	dyn_drv.collect(b, a, "cargo-vendor", v.layout, v.drvs)
end
