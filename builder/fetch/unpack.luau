--!strict
-- Unpacks an archive for source.luau and uptrack, which must agree on the resulting hash. A single top-level
-- directory is stripped, as in most tarballs. Archives without one, such as deno's release zips, are kept as
-- they are
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

type Path = types.Path

return function(b: types.Host, archive: Path, to: Path)
	local stage = (to.parent / `{to.name}.unpack`):mkdir()
	local function extract(from: Path)
		b.run { "bsdtar -xf ? -C ? --no-same-owner --no-same-permissions", from, stage }
	end
	extract(archive)
	-- In a .deb, the files are in data.tar
	local data = lists.filter(stage:children(), function(p: Path)
		return p.name:match "^data%.tar%.[a-z0-9]+$" ~= nil
	end)
	if #data == 1 and (stage / "debian-binary"):exists() then
		extract(data[1])
		for _, p in stage:children() do
			if p == data[1] or p.name == "debian-binary" or strings.starts(p.name, "control.tar") then
				p:remove()
			end
		end
	end
	stage:make_writable()
	local top = stage:children()
	if #top == 1 and top[1].kind == "dir" then
		top[1]:move(to)
		stage:remove()
	else
		stage:move(to)
	end
end
