--!strict
-- Producer for fetch.hexDeps: the packages of mix.lock or rebar.lock, laid out like Hex's own cache
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local locks = require "./locks"
local types = require "../types"

local REPO = "https://repo.hex.pm/tarballs"

return function(b: types.Build, a: dyn_drv.Args)
	local dir = b.path(a.source) / a.root
	local mix = dir / "mix.lock"
	local packages = if mix:exists() then locks.mix(mix:read()) else locks.rebar((dir / "rebar.lock"):read())
	local rows = lists.map(packages, function(p): dyn_drv.Row
		local file = `{p.name}-{p.version}.tar`
		return { to = `packages/hexpm/{file}`, file = file, url = `{REPO}/{file}`, sha256 = p.sha256 }
	end)
	dyn_drv.collect_links(b, a, "hex-deps", rows)
end
