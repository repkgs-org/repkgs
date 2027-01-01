--!strict
-- Producer for fetch.luaRocksSet: the rocks of locks/luarocks.toml as a local rocks server.
-- The manifest lists only the locked versions, so `luarocks make` either picks those or fails
local dyn_drv = require "./dyn_drv"
local types = require "../types"

local insert = table.insert

local LUAROCKS = "https://luarocks.org"

return function(b: types.Build, a: dyn_drv.Args)
	local rows: { dyn_drv.Row } = {}
	local manifest = { "commands = {}", "modules = {}", "repository = {" }
	for name, locked in b.toml.read(a.locks).luarocks do
		local file = `{name}-{locked.version}.src.rock`
		insert(rows, { to = file, file = file, url = `{LUAROCKS}/{file}`, integrity = locked.sha256 })
		insert(manifest, `   ["{name}"] = \{ ["{locked.version}"] = \{ \{ arch = "src" } } },`)
	end
	insert(manifest, "}")
	local lua = a.luaVersion:match "^%d+%.%d+"
	assert(lua, `luaRocksSet: no lua version: {a.luaVersion}`)
	dyn_drv.collect_links(b, a, "luarocks-set", rows, {
		{ write = table.concat(manifest, "\n"), to = `manifest-{lua}` },
	})
end
