--!strict
-- Fills [go] of locks/go.toml with the sha256 of the .zip and .mod for every module version in a go.sum. Nix
-- cannot use the h1: hashes in go.sum, which cover the list of files in the zip and not the zip itself. `go`
-- still verifies them
local locks = require "../../../../builder/fetch/locks"
local nix = require "./nix"
local types = require "../../../../builder/types"

export type Hashes = { mod: string?, zip: string? }

-- Returns {["<module>@<version>"]: {mod, zip?}} for the go.sum in `dir`. Hashes in `old` are not fetched again.
-- An entry in `old` can lack the zip if no other package needed it, and it is added here
return function(b: types.Build, dir: types.Path, old: { [string]: Hashes }): { [string]: Hashes }
	local out: { [string]: Hashes } = {}
	local urls: { string }, targets = {}, {} :: { { key: string, field: string } }
	for _, m in locks.go_sum((dir / "go.sum"):read()) do
		local known: Hashes = old[m.key] or {}
		out[m.key] = { mod = known.mod, zip = known.zip }
		for _, field in { "mod", "zip" } do
			if (known :: any)[field] or (field == "zip" and not m.zip) then
				continue
			end
			local version = locks.proxy_case(m.version)
			table.insert(urls, `https://proxy.golang.org/{locks.proxy_case(m.path)}/@v/{version}.{field}`)
			table.insert(targets, { key = m.key, field = field })
		end
	end
	for i, hash in nix.prefetch(b, urls) do
		(out[targets[i].key] :: any)[targets[i].field] = hash
		b.log("", `  {targets[i].key} {targets[i].field}`)
	end
	return out
end
