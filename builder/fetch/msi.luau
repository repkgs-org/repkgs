--!strict
-- Reads tables of a Windows Installer file from the streams that `7zz x foo.msi` extracts (!_StringPool,
-- !_StringData, !_Columns, !<Table>). Tables are stored by column, integers are offset by 0x8000 or 0x80000000,
-- and strings are indexes into a pool
local lists = require "../lists"
local types = require "../types"

local insert = table.insert

type Path = types.Path
-- "s" for a string reference, or the size of an integer in bytes (2 or 4)
type Kind = string | number
type Pool = { strings: { string }, ref: number }
type Row = { [string]: any }

local msi = {}

-- `at` is a zero-based offset
local function int(data: string, at: number, width: number): number
	return (string.unpack(`<I{width}`, data, at + 1)) :: any
end

local function string_pool(dir: Path): Pool
	local pool, data = (dir / "!_StringPool"):read(), (dir / "!_StringData"):read()
	local out: { string } = {}
	local at, from = 4, 0
	while at < #pool do
		local len, refs = int(pool, at, 2), int(pool, at + 2, 2)
		at += 4
		if len == 0 and refs ~= 0 then -- the next entry holds the length of a long string
			len = int(pool, at, 4)
			at += 4
		end
		insert(out, data:sub(from + 1, from + len))
		from += len
	end
	return { strings = out, ref = if int(pool, 0, 4) >= 0x80000000 then 3 else 2 }
end

-- Returns the cells of each row in the order of `kinds`, with nil for null
local function rows(data: string, kinds: { Kind }, pool: Pool): { { any } }
	local widths = lists.map(kinds, function(kind): number
		return if kind == "s" then pool.ref else kind :: number
	end)
	local width = 0
	for _, w in widths do
		width += w
	end
	local count = #data // width
	local out: { { any } } = {}
	for r = 1, count do
		local row: { any }, start = {}, 0
		for c, w in widths do
			local v = int(data, start + (r - 1) * w, w)
			if kinds[c] == "s" then
				row[c] = pool.strings[v]
			elseif v ~= 0 then
				row[c] = v - (if w == 2 then 0x8000 else 0x80000000)
			end
			start += count * w
		end
		out[r] = row
	end
	return out
end

-- Returns rows keyed by column name, or an empty list when the table does not exist
function msi.read(dir: Path, name: string): { Row }
	local file = dir / `!{name}`
	if not file:exists() then
		return {}
	end
	local pool = string_pool(dir)
	local names: { string }, kinds: { Kind } = {}, {}
	for _, column in rows((dir / "!_Columns"):read(), { "s", 2, "s", 2 } :: { Kind }, pool) do
		if column[1] == name then
			local kind = column[4]
			insert(names, column[3])
			insert(kinds, if bit32.btest(kind, 0x800) then "s" elseif bit32.band(kind, 0xff) == 2 then 2 else 4)
		end
	end
	if #names == 0 then
		return {}
	end
	return lists.map(rows(file:read(), kinds, pool), function(cells): Row
		local row: Row = {}
		for i, column in names do
			row[column] = cells[i]
		end
		return row
	end)
end

function msi.cabinets(dir: Path): { string }
	local out: { string } = {}
	for _, media in msi.read(dir, "Media") do
		if media.Cabinet then
			insert(out, media.Cabinet)
		end
	end
	return out
end

-- "SHORT|long:source" -> "long"
local function long(name: string): string
	local parts = name:split "|"
	return parts[#parts]:split(":")[1]
end

-- `id` is the File key, which is also the member name in the cabinet. `path` is where the file gets installed
function msi.install_paths(dir: Path): { { id: string, path: string } }
	local directories: { [string]: Row } = {}
	for _, d in msi.read(dir, "Directory") do
		directories[d.Directory] = d
	end
	local function under(id: string?): string -- "" or ends with "/"
		local d = if id then directories[id] else nil
		if not d then
			return ""
		end
		local name = long(d.DefaultDir)
		return under(d.Directory_Parent) .. if name == "." or name == "SourceDir" then "" else `{name}/`
	end
	local component: { [string]: string } = {}
	for _, c in msi.read(dir, "Component") do
		component[c.Component] = c.Directory_
	end
	return lists.map(msi.read(dir, "File"), function(f)
		local directory = component[f.Component_]
		assert(directory, `{dir.name}: file {f.File} has no component {f.Component_}`)
		return { id = f.File :: string, path = under(directory) .. long(f.FileName) }
	end)
end

return msi
