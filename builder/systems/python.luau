--!strict
-- Builds and installs one Python package through its PEP 517 backend
local core = require "../core"
local exports = require "../exports"
local lists = require "../lists"
local strings = require "../strings"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Options = { root: string, backend: string, module: string? }

local python = {}

python.options = {
	backend = {
		default = "setuptools",
		doc = "PEP 517 backend when pyproject.toml names none: setuptools, flit_core, maturin",
	},
	module = { type = "string", doc = "module the import test loads (null: the package name with - as _)" },
}

function python.site_packages(roots: { Path }): { Path }
	local found: { Path } = {}
	for _, root in roots do
		found = lists.concat(found, root:glob("lib/python3*/site-packages", "any"))
	end
	return found
end

local function dep_roots(deps: { types.Dep }): { Path }
	return lists.map(deps, function(d: types.Dep): Path
		return d.root
	end)
end

-- Includes what the build tools propagate, because a backend imports its own dependencies
function python.tool_site_packages(b: Build): { Path }
	local tools: { Path } = {}
	for _, dir in b.split_paths(b.env.PATH) do
		local root = b.path(dir).parent
		if #python.site_packages { root } > 0 then
			table.insert(tools, root)
		end
	end
	return python.site_packages(dep_roots(exports.closure(b, tools)))
end

function python.setup(b: Build, o: Options)
	b.env.PYTHONDONTWRITEBYTECODE = "1"
	b.env.PIP_NO_INDEX = "1"
	-- The source tree comes last, so that a backend such as flit_core or setuptools can build itself
	local root = core.project_dir(b, o.root)
	local own = lists.filter({ root, root / "src" }, function(d: Path)
		return d:exists()
	end)
	b.env.PYTHONPATH =
		b.join_paths(lists.concat(python.site_packages(dep_roots(b.deps)), python.tool_site_packages(b), own))
end

-- For example python3.14
function python.versioned_name(b: Build): string
	return `python{b.output { "python3", "-c", 'import sys; print("%d.%d" % sys.version_info[:2])' }}`
end

-- Builds the project in b.cwd with the backend that its pyproject.toml names
function python.build_wheel(b: Build, outdir: Path, args: { string }, env: { [string]: string }?)
	b.run { "python3 -m build --wheel --no-isolation --skip-dependency-check --outdir ? ? .", outdir, args, env = env }
end

function python.build(b: Build, o: Options)
	local dist = b.build / "dist"
	if o.backend == "maturin" then
		-- Call maturin directly, since its PEP 517 backend only runs the same command. The package lists cargo
		-- in `uses` for the cargo setup. auditwheel would bundle our libunwind, which is only useful for wheels
		-- on PyPI. When cross compiling, maturin does not run the interpreter and needs the version in its name
		b.run {
			"maturin build --release --offline -j? --interpreter ? --auditwheel skip -o ?",
			b.njobs,
			python.versioned_name(b),
			dist,
		}
	elseif o.backend == "flit_core" then
		-- flit_core can build wheels on its own, which bootstraps the other build tools
		b.run { "python3 -m flit_core.wheel --outdir ? .", dist }
	else
		python.build_wheel(b, dist, {})
	end
end

-- Scripts run under another package's interpreter and are executed again by path (meson --internal), so an
-- environment variable does not work. Instead, each script adds the site-packages directories to sys.path,
-- relative to its own location
local function scripts_find_packages(b: Build)
	local relative = lists.map(
		python.site_packages(lists.concat({ b.out }, dep_roots(b.deps))),
		function(p: Path): string
			return if p:within(b.out) then `../{p:from(b.out)}` else `../../{p:from(b.store)}`
		end
	)
	local boot = "import os, sys; sys.path[0:0] = [os.path.join(os.path.dirname(os.path.realpath(__file__)), p) "
		.. `for p in {b.json.encode(relative)}]`
	for _, f in (b.out / "bin"):children() do
		if f.kind ~= "file" or f:read(2) ~= "#!" then
			continue
		end
		local lines = f:lines()
		if strings.has(lines[1], "python") then
			-- installer wrote the path of the build machine's python
			if b.platform.cross then
				lines[1] = "#!/usr/bin/env python3"
			end
			table.insert(lines, 2, boot)
			f:write(table.concat(lines, "\n"))
		end
	end
end

-- Unpacks the wheel directly while installer itself is not packaged yet. The bytecode records source paths
-- relative to the prefix, as in the standard library
function python.install(b: Build)
	local wheel = b.build:glob("dist/*.whl")[1]
	assert(wheel, "no wheel in dist/")
	if b.try("python3 -c 'import installer'").code == 0 then
		b.run { "python3 -m installer --prefix ? --no-compile-bytecode ?", b.out, wheel }
	else
		local dir = (b.out / "lib" / python.versioned_name(b) / "site-packages"):mkdir()
		b.run { "bsdtar -xf ? -C ?", wheel, dir }
	end
	b.run { "python3 -m compileall -q -o 0 -o 1 -s ? ?", b.out, b.out / "lib" }
	scripts_find_packages(b)
	-- Importing this package also needs its dependencies, so propagate them to dependents. finish merges this
	-- file into the final exports.json
	local propagate = lists.map(b.dependencies, tostring)
	local file = b.out / "nix-support/exports.json"
	file:write(b.json.encode(b.json.object { { "propagate", propagate } }, 2))
end

-- Runs after install and imports from $out, not from the source tree
function python.test(b: Build, o: Options)
	local module = o.module or strings.replace(b.spec.name, "-", "_")
	local env = { PYTHONPATH = b.join_paths { b.join_paths(python.site_packages { b.out }), b.env.PYTHONPATH } }
	b.run { "python3", "-c", `import {module}`, cwd = b.build, env = env }
end

return python
