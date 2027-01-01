--!strict
-- Reads and writes locks/<eco>.toml, and fills it from the [locks] of packages.
-- The files have one sorted line per entry, so that additions on two branches merge as text (merge=union in
-- .gitattributes). `normalize` repairs the order and duplicate lines after such a merge
local lists = require "../../../../builder/lists"
local lock_go = require "./lock_go"
local lock_hackage = require "./lock_hackage"
local lock_luarocks = require "./lock_luarocks"
local nix = require "./nix"
local pipeline = require "./pipeline"
local strings = require "../../../../builder/strings"
local sys_libs = require "../../../../builder/sys_libs"
local types = require "../../../../builder/types"

local w = strings.words

type Build = types.Build
type Entries = { [string]: any }
export type Used = { eco: string, keys: { string } }

local locks = {}

local function count(entries: Entries): number
	return #lists.keys(entries)
end

-- $UPTRACK_LOCKS defaults to <root>/locks
local function file(b: Build, eco: string): types.Path
	return b.path(b.env.UPTRACK_LOCKS or `{nix.root(b)}/locks`) / `{eco}.toml`
end

local function read(b: Build, eco: string): Entries
	local f = file(b, eco)
	return if f:exists() then b.toml.read(f)[eco] else {}
end

local function render(eco: string, entries: Entries): string
	local lines = { `[{eco}]` }
	for _, key in lists.keys(entries) do
		local fields = lists.map(lists.keys(entries[key]), function(field): string
			return `{field} = "{entries[key][field]}"`
		end)
		table.insert(lines, `"{key}" = \{ {table.concat(fields, ", ")} }`)
	end
	return table.concat(lines, "\n") .. "\n"
end

local function write(b: Build, eco: string, entries: Entries)
	local f = file(b, eco)
	f:write(render(eco, entries))
end

-- TOML rejects duplicate keys, so identical lines are dropped before parsing. Different values for one key
-- remain an error
function locks.normalize(b: Build, f: types.Path)
	local eco = f.name:match "^(.*)%.toml$"
	assert(eco, `{f}: no locks/<eco>.toml`)
	local text = f:read()
	local once = table.concat(lists.unique(text:split "\n"), "\n")
	local entries = b.toml.decode(once)[eco]
	assert(entries, `{f}: no [{eco}]`)
	local normal = render(eco, entries)
	if normal ~= text then
		f:write(normal)
	end
end

-- nix-build works for fetched sources. An in-tree source (./src) is a plain path, which only `nix eval` returns
local function source(b: Build, package: pipeline.Package): types.Path
	local attr = `{package.name}.src`
	local ok, built = pcall(nix.build, b, attr)
	if ok then
		return b.path(built)
	end
	local plain = b.try { w "nix eval --raw -f", nix.root(b), attr }
	if plain.code ~= 0 or not b.path(plain.out):exists() then
		error(built, 0)
	end
	return b.path(plain.out)
end

-- Adds the dependencies of a package at its current pin to the tables. Existing entries are not fetched again.
-- Returns the keys that this package uses, for `prune`
function locks.add(b: Build, package: pipeline.Package): { Used }
	if not next(package.locks) then
		return {}
	end
	local used: { Used } = {}
	local src = source(b, package)
	for eco, sub in package.locks do
		local old = read(b, eco)
		local mine: Entries
		if eco == "go" then
			mine = lock_go(b, src / sub, old)
		elseif eco == "hackage" then
			local attr = `{package.name}.spec.cabal`
			local options = nix.output(b, attr, { w "nix eval --json -f", nix.root(b), attr })
			mine = lock_hackage.lock(b, src, sub, b.json.decode(options), old)
		else
			mine = lock_luarocks(b, src / sub, old)
		end
		local new: Entries = {}
		for _, from in { old, mine } do
			for key, value in from do
				new[key] = value
			end
		end
		b.log("", `  {eco}: {count(mine)} entries, {count(new) - count(old)} new`)
		write(b, eco, new)
		if eco == "hackage" then
			-- The source has no lock file that `prefetch` could read, so `sys` comes from the solved package
			-- names
			pipeline.set_sys(b, package, sys_libs.wanted_for(b, "hackage", lists.keys(mine)))
		end
		table.insert(used, { eco = eco, keys = lists.keys(mine) })
	end
	return used
end

-- Drops all entries that are not in `used`
function locks.prune(b: Build, used: { Used })
	for _, group in
		lists.group(used, function(u)
			return u.eco
		end)
	do
		local old, kept = read(b, group.key), {} :: Entries
		for _, u in group.items do
			for _, key in u.keys do
				kept[key] = old[key]
			end
		end
		b.log("", `{group.key}: kept {count(kept)}, dropped {count(old) - count(kept)}`)
		write(b, group.key, kept)
	end
end

return locks
