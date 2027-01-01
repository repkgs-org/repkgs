--!strict
-- Second stage of fetch.pythonDeps: vendors the crates of every sdist and source tree with a Cargo.lock into
-- vendor/<name>/. This needs its own stage because the sdists must be downloaded before their Cargo.lock can be
-- read
local crates = require "./crates"
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

type Lock = { name: string, lock: string }

return function(b: types.Build, a: dyn_drv.Args)
	local s = b.json.read(a.stage_attrs)
	local found: { Lock } = {}
	for _, d in s.sdists do
		for _, member in strings.lines(b.output { "bsdtar -tf ?", d.out }) do
			if member:match "^[^/]+/Cargo%.lock$" then
				table.insert(found, { name = d.name, lock = b.output { "bsdtar -xOf ? ?", d.out, member } })
				break
			end
		end
	end
	for _, t in s.trees do
		local lock = b.path(t.dir) / "Cargo.lock"
		if lock:exists() then
			table.insert(found, { name = t.name, lock = lock:read() })
		end
	end
	local layout: { dyn_drv.Entry } = s.layout
	local drvs: { string } = s.drvs
	for _, f in found do
		local vendor = crates.vendor(b, f.lock, `vendor/{f.name}/`)
		layout = lists.concat(layout, vendor.layout)
		drvs = lists.concat(drvs, vendor.drvs)
	end
	if #found > 0 then
		local names = lists.map(found, function(f)
			return f.name
		end)
		b.log("pythonDeps", `crates for {table.concat(names, " ")}`)
	end
	dyn_drv.collect(b, a, "python-deps", layout, drvs, { srcs = s.srcs :: { string } })
end
