--!strict
-- Solves the rocks of locks/luarocks.toml, the one version set that all Lua packages share, by installing the
-- dependencies of a rockspec from luarocks.org into a scratch tree. If another package locked a different
-- version of a rock, the new one replaces it and the change is logged
local cli = require "../../../../tools/cli"
local nix = require "./nix"
local strings = require "../../../../builder/strings"
local types = require "../../../../builder/types"

local w = strings.words
local insert = table.insert

type Build = types.Build
-- `sha256` is the hash of the .src.rock, which has to be downloaded because luarocks.org publishes none
export type Entry = { version: string, sha256: string }

local LUAROCKS = "https://luarocks.org"

local function solve(b: Build, work: types.Path, src: types.Path): { { name: string, version: string } }
	-- C modules need the tree's cc
	local bin = `{nix.build(b, "luarocks")}/bin`
	local luarocks = `{bin}/luarocks`
	local env = { PATH = b.join_paths { bin, `{nix.build(b, "toolchain")}/bin`, b.env.PATH } }
	src:real():copy(work)
	local tree = work / ".tree"
	local options = w "--only-deps --deps-mode one"
	local from = `--only-server={LUAROCKS}`
	local r = b.try { luarocks, "make", "--tree", tree, options, from, cwd = work, env = env }
	if r.code ~= 0 then
		error(`luarocks make: {nix.tail(r.out .. r.err, 10)}`, 0)
	end
	local out = {}
	local installed = b.output { "? list --tree ? --porcelain", luarocks, tree }
	for name, version in installed:gmatch "([^\t\n]+)\t([^\t\n]+)[^\n]*" do
		if name and version then
			insert(out, { name = name, version = version })
		end
	end
	return out
end

return function(b: Build, src: types.Path, old: { [string]: Entry }): { [string]: Entry }
	local out: { [string]: Entry } = {}
	local urls: { string }, moved = {}, {} :: { { name: string, version: string } }
	local rocks = cli.with_temp_dir(b, function(work): { { name: string, version: string } }
		return solve(b, work, src)
	end)
	for _, p in rocks do
		local known = old[p.name]
		if known and known.version == p.version then
			out[p.name] = known
			continue
		end
		b.log("", `  {p.name} {p.version}{if known then ` (was {known.version})` else ""}`)
		insert(urls, `{LUAROCKS}/{p.name}-{p.version}.src.rock`)
		insert(moved, p)
	end
	for i, hash in nix.prefetch(b, urls) do
		out[moved[i].name] = { version = moved[i].version, sha256 = hash }
	end
	return out
end
