--!strict
-- Fetches the crates of a Cargo.lock into the layout of a cargo vendor directory
local dyn_drv = require "./dyn_drv"
local types = require "../types"

local insert = table.insert

type Build = types.Build
export type Crate = { dir: string, file: string, url: string, sha256: string }

local crates = {}

local CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"

-- Workspace members have no `source`. Anything else must come from crates.io
function crates.locked(lock: any, prefix: string): { Crate }
	local packages: { any } = lock.package
	assert(packages, "cargoVendor: no [[package]] in Cargo.lock")
	local rows: { Crate }, foreign = {}, {}
	for _, p in packages do
		if p.source == CRATES_IO then
			local id = `{p.name}-{p.version}`
			assert(p.checksum, `cargoVendor: no checksum for {id}`)
			insert(rows, {
				dir = prefix .. id,
				file = `{id}.tar.gz`,
				url = `https://static.crates.io/crates/{p.name}/{id}.crate`,
				sha256 = p.checksum,
			})
		elseif p.source then
			insert(foreign, `{p.name} ({p.source})`)
		end
	end
	assert(#foreign == 0, `cargoVendor: unsupported sources: {table.concat(foreign, ", ")}`)
	return rows
end

-- `prefix` is "" or "<dir>/", so that several vendor directories fit into one output
function crates.vendor(b: Build, lock: string, prefix: string): { layout: { dyn_drv.Entry }, drvs: { string } }
	local fetched = dyn_drv.fetchurls(b, crates.locked(b.toml.decode(lock), prefix))
	local layout: { dyn_drv.Entry } = {}
	for _, c in fetched do
		insert(layout, { unpack = c.out, to = c.dir })
		local checksum = b.json.object { { "files", b.json.object {} }, { "package", c.sha256 } }
		insert(layout, dyn_drv.json_file(b, `{c.dir}/.cargo-checksum.json`, checksum))
	end
	return { layout = layout, drvs = dyn_drv.drvs(fetched) }
end

return crates
