--!strict
-- Producer for fetch.hackageSet: all packages of locks/hackage.toml as a `file+noindex` repository for cabal.
-- The .cabal file beside each tarball is the pinned Hackage revision, which replaces the one in the tarball
local dyn_drv = require "./dyn_drv"
local types = require "../types"

local HACKAGE = "https://hackage.haskell.org/package"

return function(b: types.Build, a: dyn_drv.Args)
	local rows: { dyn_drv.Row } = {}
	for name, e in b.toml.read(a.locks).hackage do
		local id = `{name}-{e.version}`
		local tarball, cabal = `{id}.tar.gz`, `{id}.cabal`
		table.insert(rows, { to = tarball, file = tarball, url = `{HACKAGE}/{id}/{tarball}`, integrity = e.src })
		table.insert(rows, {
			to = cabal,
			file = `{id}-r{e.rev}.cabal`,
			url = `{HACKAGE}/{id}/revision/{e.rev}.cabal`,
			integrity = e.cabal,
		})
	end
	dyn_drv.collect_links(b, a, "hackage-set", rows)
end
