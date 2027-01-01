--!strict
-- nix-support/exports.json: what a package offers its dependents. The file is in nix-support/ because `nix
-- profile` and nixpkgs' buildEnv skip that directory. At the root, any two packages would clash
local lists = require "./lists"
local names = require "./names"
local strings = require "./strings"
local types = require "./types"

local w = strings.words

local insert = table.insert

type Build = types.Build
type Path = types.Path
type Exports = types.Exports

local FIELDS = w "name includeDirs libDirs libs pkgconfigDirs aclocalDirs env propagate dllDirs"
local NOTHING = { includeDirs = {}, libDirs = {}, libs = {}, pkgconfigDirs = {}, aclocalDirs = {} }
local CPUS = w "x86_64 aarch64 riscv64 loongarch64 powerpc64le"

local exports = {}

-- <hash>-<name>[-<platform>] becomes <name>
local function package_name(root: Path): string
	local name = root.name:sub(34)
	for _, cpu in CPUS do
		name = name:match(`^(.-)%-{cpu}%-[%w_%-]+$`) or name
	end
	return name
end

-- Missing fields default to what the tree contains
function exports.of(b: Build, root: Path): Exports
	local file = root / "nix-support/exports.json"
	local e = if file:exists() then b.json.read(file) else {}
	local function expand(s: string): string
		return strings.replace(strings.replace(s, "{root}", root), "{store}", root.parent)
	end
	local env: { { any } } = {}
	for name, value in e.env or {} do
		insert(env, { name, expand(value) })
	end
	local function existing(...: string): { string }
		return lists.filter({ ... }, function(d: string)
			return (root / d):exists()
		end)
	end
	return {
		name = e.name or package_name(root),
		includeDirs = e.includeDirs or existing "include",
		libDirs = e.libDirs or existing "lib",
		libs = e.libs or {},
		pkgconfigDirs = e.pkgconfigDirs or existing("lib/pkgconfig", "share/pkgconfig"),
		aclocalDirs = e.aclocalDirs or existing "share/aclocal",
		env = b.json.object(env),
		propagate = e.propagate or {},
		dllDirs = if e.dllDirs then lists.map(e.dllDirs, expand) else nil,
	}
end

-- `roots` plus everything they `propagate`, breadth first and without duplicates
function exports.closure(b: Build, roots: { Path }): { types.Dep }
	local queue = lists.unique(roots)
	local done: { types.Dep } = {}
	while #done < #queue do
		local d: any = exports.of(b, queue[#done + 1])
		d.root = queue[#done + 1]
		insert(done, d)
		queue = lists.unique(lists.concat(queue, lists.map(d.propagate, b.path)))
	end
	return done
end

function exports.dirs(deps: { types.Dep }, field: "includeDirs" | "libDirs" | "pkgconfigDirs" | "aclocalDirs"): { Path }
	local out: { Path } = {}
	for _, d in deps do
		for _, rel in d[field] do
			insert(out, d.root / rel)
		end
	end
	return out
end

-- Replaces store paths with the placeholders that launch expands
function exports.template(text: types.Text, out: Path, store: Path): string
	return strings.replace(strings.replace(tostring(text), out, "{root}"), store, "{store}")
end

-- The .pc files and cmake configs that ours require, as pkgconfig/<name>.pc and cmake/<name>
local function wanted_files(b: Build, own: Exports): { [string]: boolean }
	local wanted: { [string]: boolean } = {}
	for _, d in own.pkgconfigDirs do
		for _, f in b.out:files(`{d}/*.pc`) do
			for _, line in f:lines() do
				local names = line:match "^Requires:(.*)" or line:match "^Requires%.private:(.*)"
				for n in string.gmatch(names or "", "[^,%s]+") do
					wanted[`pkgconfig/{n:lower()}.pc`] = true
				end
			end
		end
	end
	for _, f in b.out:files "lib/cmake/**.cmake" do
		for n in string.gmatch(f:read(), "find_dependency%s*%(%s*([%w_%-]+)") do
			wanted[`cmake/{n:lower()}`] = true
		end
	end
	return wanted
end

-- The dependencies that provide those files
local function required(b: Build, own: Exports): { string }
	local wanted = wanted_files(b, own)
	local roots: { [string]: boolean } = {}
	for _, d in b.deps do
		for _, f in d.root:glob("{lib,share}/{pkgconfig,cmake}/*", "any") do
			if wanted[`{f.parent.name}/{f.name:lower()}`] then
				roots[d.root.text] = true
			end
		end
	end
	return lists.keys(roots)
end

function exports.write(b: Build)
	local e: any = exports.of(b, b.out)
	e.libs = names.linkable_libs(b.platform, b.out / "lib")
	for k, v in if b.spec.exports == false then NOTHING else b.spec.exports or {} do
		e[k] = v
	end
	e.name = b.spec.name
	e.propagate = lists.unique(lists.concat(e.propagate, required(b, e)))
	e.dllDirs = if e.dllDirs and #e.dllDirs > 0 then lists.map(e.dllDirs, b.template) else nil
	local record = b.json.record(e, FIELDS)
	local file = b.out / "nix-support/exports.json"
	file:write(b.json.encode(record, 2))
	b.log("exports", b.json.encode(record))
end

return exports
