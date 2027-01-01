--!strict
-- Selects what to install from a uv.lock: the runtime closure of the project, and a wheel or sdist per package
local strings = require "../strings"
local lists = require "../lists"
local pep508 = require "../pep508"

type Vars = { [string]: string }
type Edge = { name: string, version: string?, marker: string?, extra: { string }? }
export type Package = {
	name: string,
	version: string?,
	source: any,
	dependencies: { Edge }?,
	["optional-dependencies"]: { [string]: { Edge } }?,
	["dev-dependencies"]: { [string]: { Edge } }?,
	["resolution-markers"]: { string }?,
	wheels: { { url: string, hash: string } }?,
	sdist: { url: string, hash: string }?,
}
export type Artefact = { url: string, hash: string, kind: "wheel" | "sdist" }

local uv = {}

-- The project is the entry with source "." or with the normalised name from pyproject.toml
function uv.project(packages: { Package }, pyproject: any): Package
	local project = pyproject.project
	local name = strings.gsub(string.lower(project and project.name or ""), "[-_.]+", "-")
	for _, p in packages do
		local source = p.source or {}
		if p.name == name or source.editable == "." or source.virtual == "." then
			return p
		end
	end
	error(`pythonDeps: uv.lock has no entry for the project {name}`, 0)
end

-- Follows `dependencies` whose markers hold. uv can lock several versions of one package. The version on the
-- edge or the resolution-markers of the entry select one
function uv.closure(packages: { Package }, project: Package, extras: { string }, vars: Vars): { Package }
	local by_name: { [string]: { Package } } = {}
	for _, p in packages do
		by_name[p.name] = by_name[p.name] or {}
		table.insert(by_name[p.name], p)
	end
	-- Locks repeat a few distinct markers hundreds of times
	local known: { [string]: boolean } = {}
	local function holds(marker: string): boolean
		if known[marker] == nil then
			known[marker] = pep508.evaluate(marker, vars)
		end
		return known[marker]
	end
	local function edges(package: Package, wanted: { string }): { Edge }
		local all: { Edge } = package.dependencies or {}
		for _, e in wanted do
			all = lists.concat(all, (package["optional-dependencies"] or {})[e] or {})
		end
		return lists.filter(all, function(edge: Edge): boolean
			return edge.marker == nil or holds(edge.marker)
		end)
	end
	local function pick(edge: Edge): Package
		local candidates = by_name[edge.name]
		assert(candidates, `pythonDeps: {edge.name} is not in uv.lock`)
		if edge.version then
			for _, c in candidates do
				if c.version == edge.version then
					return c
				end
			end
			error(`pythonDeps: {edge.name} {edge.version} is not in uv.lock`, 0)
		elseif #candidates == 1 then
			return candidates[1]
		end
		local ours = lists.filter(candidates, function(c: Package): boolean
			return lists.any(c["resolution-markers"] or {}, holds)
		end)
		local versions = lists.map(candidates, function(c: Package): string
			return c.version or "?"
		end)
		assert(
			#ours == 1,
			`pythonDeps: {edge.name} has {table.concat(versions, ", ")} in uv.lock and resolution-markers pick {#ours} of them`
		)
		return ours[1]
	end

	-- Packages are returned in the order of first appearance. `extras` are the ones already expanded
	local names: { string } = {}
	local visited: { [string]: { extras: { string }, entry: Package } } = {}
	local queue, at = edges(project, extras), 1
	while at <= #queue do
		local edge = queue[at]
		at += 1
		local wanted, done = edge.extra or {}, visited[edge.name]
		if done and #lists.without(wanted, done.extras) == 0 then
			continue
		elseif not done then
			table.insert(names, edge.name)
		end
		local target = pick(edge)
		local expanded = if done then done.extras else {}
		visited[edge.name] = { extras = lists.unique(lists.concat(expanded, wanted)), entry = target }
		local more = edges(target, wanted)
		table.move(more, 1, #more, #queue + 1, queue)
	end
	return lists.map(names, function(name)
		return visited[name].entry
	end)
end

-- Ranks a wheel: 0 for pure Python, 1 for exactly our CPython version, 2 for abi3 or no ABI on our cpu, nil
-- when incompatible. File names are <name>-<version>[-<build>]-<python tag>-<abi tag>-<platform tag>.whl, where
-- a tag can be a set such as "py2.py3"
function uv.wheel_rank(file: string, python_version: string, cpu: string): number?
	local fields = string.split(strings.cut_end(file, ".whl"), "-")
	if #fields < 5 then
		return nil
	end
	local abi, platform = fields[#fields - 1], fields[#fields]
	local version = python_version:split "."
	local ours = `cp{version[1]}{version[2] or ""}` -- such as "cp314"
	local function minor(cp: string): number
		return tonumber(cp:sub(4)) or 0
	end
	local python_ok = lists.any(string.split(fields[#fields - 2], "."), function(t: string)
		return t == ours
			or t:match "^py3%d*$" ~= nil
			or (abi == "abi3" and t:match "^cp3%d+$" ~= nil and minor(t) <= minor(ours))
	end)
	if not python_ok then
		return nil
	elseif abi == "none" and platform == "any" then
		return 0
	end
	local platform_ok = lists.any(platform:split ".", function(t: string)
		local system = if strings.ends(t, `_{cpu}`) then t:sub(1, -#cpu - 2) else ""
		return system == "linux" or system:match "^manylinux[%d_]*$" ~= nil
	end)
	if not platform_ok then
		return nil
	end
	return if abi == ours then 1 elseif abi == "abi3" or abi == "none" then 2 else nil
end

export type Choice = { force_sdist: boolean, prefer_sdist: boolean, python_version: string, cpu: string }

-- A forced sdist still yields to a pure Python wheel, which has nothing to link
function uv.artefact(package: Package, c: Choice): Artefact
	assert(
		package.source and package.source.registry,
		`pythonDeps: {package.name} comes from no registry; uv.lock records no hash for that`
	)
	local best, best_rank
	for _, w in package.wheels or {} do
		local rank = uv.wheel_rank(strings.basename(w.url), c.python_version, c.cpu)
		if rank and (not best_rank or rank < best_rank) then
			best, best_rank = w, rank
		end
	end
	local sdist = package.sdist
	if best and not (sdist and (c.prefer_sdist or (c.force_sdist and best_rank ~= 0))) then
		return { url = best.url, hash = best.hash, kind = "wheel" }
	end
	assert(
		sdist,
		`pythonDeps: {package.name} {package.version}: no wheel for cp{c.python_version} linux/{c.cpu} and no sdist`
	)
	return { url = sdist.url, hash = sdist.hash, kind = "sdist" }
end

-- Directory of a path source within the project, nil for registry and git sources
function uv.directory(package: Package): string?
	local s = package.source or {}
	return s.editable or s.directory or s.virtual
end

-- PEP 508 marker variables for CPython on Linux
function uv.marker_vars(python_version: string, cpu: string): Vars
	return {
		python_full_version = python_version,
		python_version = python_version:match "^[^.]*%.[^.]*" or python_version,
		sys_platform = "linux",
		platform_system = "Linux",
		platform_machine = cpu,
		os_name = "posix",
		implementation_name = "cpython",
		platform_python_implementation = "CPython",
		implementation_version = python_version,
		platform_release = "",
		platform_version = "",
		extra = "",
	}
end

return uv
