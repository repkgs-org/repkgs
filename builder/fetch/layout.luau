--!strict
-- Builds the output described by `layout` (see Entry in dyn_drv.luau)
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local types = require "../types"

type Entry = dyn_drv.Entry

return function(b: types.Build, a: dyn_drv.Args)
	local attrs = b.json.read(a.NIX_ATTRS_JSON_FILE)
	local out = b.path(attrs.outputs.out):mkdir()
	local tarballs = lists.filter(attrs.layout :: { Entry }, function(e: Entry)
		return e.unpack ~= nil
	end)
	b.par(tarballs, function(e: Entry)
		b.run {
			"?/bin/bsdtar -xf ? -C ? --strip-components 1 --no-same-owner --no-same-permissions",
			attrs.seed,
			e.unpack :: string,
			(out / e.to):mkdir(),
		}
	end)
	-- Tarballs can contain read-only directories
	out:make_writable()
	-- Last, to win over a file of the same name in a tarball
	for _, e in attrs.layout :: { Entry } do
		local to = out / e.to
		if e.link then
			to:link(e.link)
		elseif e.write then
			to:write(e.write)
		elseif e.copy then
			to:write(b.path(e.copy):read() .. (e.append or ""))
		elseif not e.unpack then
			error(`{e.to}: an entry of the layout without link, unpack, write or copy`, 0)
		end
	end
end
