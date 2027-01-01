--!strict
-- Producer for fetch.goModules: a GOPROXY=file:// tree with the modules of go.sum.
-- The h1: hashes in go.sum cover a file tree, not the download, so the sha256 hashes come from locks/go.toml
local dyn_drv = require "./dyn_drv"
local locks = require "./locks"
local types = require "../types"

local insert = table.insert

local PROXY = "https://proxy.golang.org"

return function(b: types.Build, a: dyn_drv.Args)
	local known = b.toml.read(a.locks).go
	-- The proxy protocol also requires <version>.info
	local rows: { dyn_drv.Row }, infos, missing = {}, {} :: { dyn_drv.Entry }, {} :: { string }
	for _, m in locks.go_sum(dyn_drv.lock(b, a, "go.sum")) do
		local hashes = known[m.key]
		-- An entry has only `mod` when no package needed the source of the module yet
		if not hashes or (m.zip and not hashes.zip) then
			insert(missing, if hashes then `{m.key} (zip)` else m.key)
			continue
		end
		local dir, version = `{locks.proxy_case(m.path)}/@v`, locks.proxy_case(m.version)
		for kind, hash in hashes do
			local file = `{version}.{kind}`
			insert(rows, {
				to = `{dir}/{file}`,
				file = `{m.path}-{file}`,
				url = `{PROXY}/{dir}/{file}`,
				integrity = hash,
			})
		end
		local info = b.json.object { { "Version", m.version } }
		insert(infos, dyn_drv.json_file(b, `{dir}/{version}.info`, info))
	end
	if #missing > 0 then
		local shown = table.concat(missing, " ", 1, math.min(5, #missing))
		error(`goModules: {#missing} modules not in locks/go.toml (\`uptrack lock <pkg>\` adds them): {shown}`, 0)
	end
	dyn_drv.collect_links(b, a, "go-modules", rows, infos)
end
