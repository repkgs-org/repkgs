--!strict
-- First stage of fetch.pythonDeps: picks a wheel or sdist for each runtime dependency in uv.lock. The
-- output has dist/<file>, vendor/<name>/ and plan.json: [{name, version, file, kind: wheel|sdist|tree, path}]
local dyn_drv = require "./dyn_drv"
local lists = require "../lists"
local locks = require "./locks"
local strings = require "../strings"
local sys_libs = require "../sys_libs"
local types = require "../types"
local urls = require "./urls"
local uv = require "./uv"

local w = strings.words

local insert = table.insert

type Build = types.Build
-- `dir` is where the source is now. `path` is the same for git sources, but relative to the project for path
-- sources, whose `file` is empty
type Tree = { name: string, version: string?, kind: string, file: string, path: string, dir: string }

local function commas(text: string): { string }
	return lists.filter(text:split ",", function(v)
		return v ~= ""
	end)
end

local function with_groups(project: uv.Package, groups: { string }): uv.Package
	local out = table.clone(project)
	local deps = project.dependencies or {}
	for _, g in groups do
		deps = lists.concat(deps, (project["dev-dependencies"] or {})[g] or {})
	end
	out.dependencies = deps
	return out
end

local function is_tree(p: uv.Package): boolean
	return uv.directory(p) ~= nil or (p.source ~= nil and p.source.git ~= nil)
end

-- Path sources stay in the project. Git sources were fetched during evaluation and arrive in `a.git` as
-- name=path lines. uv.lock has no version for projects that declare it dynamic
local function trees(packages: { uv.Package }, a: dyn_drv.Args): { Tree }
	local fetched: { [string]: string } = {}
	for _, line in strings.lines(a.git) do
		local name, path = line:match "^([^=]*)=(.*)$"
		if name and path then
			fetched[name] = path
		end
	end
	return lists.map(packages, function(p): Tree
		local dir = uv.directory(p)
		if dir then
			local here = `{a.source}/{dir}`
			return { name = p.name, version = p.version, kind = "tree", file = "", path = dir, dir = here }
		end
		local path = fetched[p.name]
		assert(path, `pythonDeps: {p.name} is a git source nix/python.nix did not fetch`)
		return { name = p.name, version = p.version, kind = "tree", file = `dist/{p.name}`, path = path, dir = path }
	end)
end

local function artefacts(b: Build, a: dyn_drv.Args, packages: { uv.Package }, no_binary: { string }): { any }
	local force_sdist = lists.concat(no_binary, sys_libs.sdist_packages(b), commas(a.sdist))
	return dyn_drv.fetchurls(
		b,
		lists.map(packages, function(p)
			local artefact = uv.artefact(p, {
				force_sdist = table.find(force_sdist, p.name) ~= nil,
				prefer_sdist = a.prefer == "sdist",
				python_version = a.pythonVersion,
				cpu = a.cpu,
			})
			return {
				name = p.name,
				version = p.version,
				file = urls.decode(strings.basename(artefact.url)),
				kind = artefact.kind,
				path = "",
				url = artefact.url,
				sha256 = strings.replace(artefact.hash, "sha256:", ""),
			}
		end)
	)
end

local function names(rows: { any }): string
	return table.concat(
		lists.map(rows, function(r): string
			return r.name
		end),
		" "
	)
end

return function(b: Build, a: dyn_drv.Args)
	local root = b.path(a.source) / a.root
	local lock = b.toml.read(root / "uv.lock")
	locks.check_version("pythonDeps: uv.lock", lock.version, { 1 })
	local pp = root / "pyproject.toml"
	local pyproject = if pp:exists() then b.toml.read(pp) else {}

	local vars = uv.marker_vars(a.pythonVersion, a.cpu)
	for name, value in b.json.decode(a.environ) do
		vars[name] = value
	end
	local project = with_groups(uv.project(lock.package, pyproject), commas(a.groups))
	local from_registry: { uv.Package }, from_tree = {}, {} :: { uv.Package }
	for _, p in uv.closure(lock.package, project, commas(a.extras), vars) do
		insert(if is_tree(p) then from_tree else from_registry, p)
	end

	local options = pyproject.tool and pyproject.tool.uv or {}
	local fetched = artefacts(b, a, from_registry, options["no-binary-package"] or {})
	local ours = trees(from_tree, a)
	local sdists = lists.filter(fetched, function(p)
		return p.kind == "sdist"
	end)
	b.log("pythonDeps", `{#fetched} packages, {names(sdists)} from sdist, {names(ours)} from trees`)

	local layout: { dyn_drv.Entry }, srcs = {}, {} :: { string }
	for _, p in fetched do
		insert(layout, { link = p.out, to = `dist/{p.file}` })
	end
	for _, t in ours do
		if t.file ~= "" then
			insert(layout, { link = t.path, to = t.file })
			insert(srcs, t.path)
		end
	end
	local function records(rows: { any }, fields: { string }): { any }
		return lists.map(rows, function(r): any
			return b.json.record(r, fields)
		end)
	end
	local plan = records(lists.concat(fetched, ours :: { any }), w "name version file kind path")
	insert(layout, dyn_drv.json_file(b, "plan.json", plan))
	local attrs = b.json.object({
		{ "layout", dyn_drv.layout(b, layout) },
		{ "drvs", dyn_drv.drvs(fetched) },
		{ "srcs", srcs },
		{ "sdists", records(sdists, { "name", "out" }) },
		{ "trees", records(ours, { "name", "dir" }) },
	} :: { { any } })
	dyn_drv.stage(b, a, "python-deps", "pypi_vendor", attrs, dyn_drv.drvs(sdists))
end
