--!strict

local insert = table.insert
local lists = {}

function lists.map<A, B>(list: { A }, f: (A) -> B): { B }
	local out = {}
	for i, v in list do
		out[i] = f(v)
	end
	return out
end

function lists.filter<A>(list: { A }, f: (A) -> boolean): { A }
	local out = {}
	for _, v in list do
		if f(v) then
			insert(out, v)
		end
	end
	return out
end

function lists.any<A>(list: { A }, f: (A) -> boolean): boolean
	for _, v in list do
		if f(v) then
			return true
		end
	end
	return false
end

function lists.concat<A>(...: { A }): { A }
	local out = {}
	for _, list in { ... } do
		table.move(list, 1, #list, #out + 1, out)
	end
	return out
end

-- `last` is inclusive and defaults to the end
function lists.slice<A>(list: { A }, first: number, last: number?): { A }
	return table.move(list, first, math.min(last or #list, #list), 1, {} :: { A })
end

-- Sorted
function lists.keys(of: { [string]: any }): { string }
	local out: { string } = {}
	for name in of do
		insert(out, name)
	end
	table.sort(out)
	return out
end

-- Optional program arguments: `run { "make", when(jobs, "-j", jobs) }`
function lists.when<A>(condition: any, ...: A?): { A }
	if not condition then
		return {}
	end
	local out: { any } = { ... }
	for i = 1, select("#", ...) do
		if out[i] == nil then
			error(`when: argument {i + 1} is nil`, 2)
		end
	end
	return out
end

-- Compares items by `tostring`
function lists.without<A>(list: { A }, those: { A }): { A }
	return lists.filter(list, function(v)
		return not lists.any(those, function(w)
			return tostring(v) == tostring(w)
		end)
	end)
end

-- Keeps the first item for each key. The key defaults to `tostring(item)`
function lists.unique<A>(list: { A }, key: ((A) -> string)?): { A }
	local seen: { [string]: boolean } = {}
	return lists.filter(list, function(v)
		local k = if key then key(v) else tostring(v)
		local new = not seen[k]
		seen[k] = true
		return new
	end)
end

-- Without duplicates
function lists.sorted(list: { string }): { string }
	local out = lists.unique(list)
	table.sort(out)
	return out
end

-- Groups are in order of first appearance
function lists.group<A>(list: { A }, key: (A) -> string): { { key: string, items: { A } } }
	local groups, at = {}, {} :: { [string]: { A } }
	for _, v in list do
		local k = key(v)
		if not at[k] then
			at[k] = {}
			insert(groups, { key = k, items = at[k] })
		end
		insert(at[k], v)
	end
	return groups
end

return lists
