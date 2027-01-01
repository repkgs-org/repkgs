--!strict
-- Installs a Python project from its uv.lock (`pyapp.deps`):
--     $out/lib/<name>/site-packages   all locked dependencies, and the project itself in mode "project"
--     $out/bin/<script>               entry points, which put that directory first on sys.path
-- Source distributions are built here without isolation, so their build backends must be build tools. Binary
-- wheels contain foreign ELF files, which implant.luau adapts
local cargo = require "./cargo"
local core = require "../core"
local implant = require "../implant"
local lists = require "../lists"
local python = require "./python"
local strings = require "../strings"
local sys_libs = require "../sys_libs"
local types = require "../types"

type Build = types.Build
type Path = types.Path
type Override = {
	patches: { string }?,
	env: { [string]: string }?,
	run: string?,
	configSettings: any,
}
type Options = {
	root: string,
	deps: string,
	check: { string },
	mode: string,
	overrides: { [string]: Override },
}
-- An entry of plan.json, which fetch.pythonDeps writes
type Planned = { kind: "wheel" | "sdist" | "tree", name: string, file: string, path: string? }

local pyapp = {}

pyapp.options = {
	check = { default = {}, doc = "modules that must import from the installed layout" },
	mode = {
		default = "project",
		doc = "project | env (dependencies and bin/python3 only) | dev (env whose python also imports $REPKGS_PROJECT). nix/python.nix sets it",
	},
	overrides = {
		default = {},
		type = "record",
		doc = "per locked package name: {patches, env, run (Luau, in its unpacked source), configSettings} for its sdist build",
	},
}

local function site_packages(b: Build): Path
	return b.out / "lib" / b.spec.name / "site-packages"
end

local function cpython(b: Build): Path
	for _, d in b.deps do
		if strings.starts(d.name, "cpython") then
			return d.root
		end
	end
	return error("pyapp: pkgs.cpython must be in dependencies", 0)
end

-- The application's site-packages is still empty here and fills up during the build
function pyapp.setup(b: Build, o: Options)
	local dirs = lists.concat({ site_packages(b):mkdir() }, python.tool_site_packages(b))
	b.env.PYTHONPATH = b.join_paths(dirs)
	b.env.PYTHONDONTWRITEBYTECODE = "1"
	b.env.PYTHONNOUSERSITE = "1"
	b.env.PIP_NO_INDEX = "1"
	sys_libs.check(b, o.root)
	for name, value in sys_libs.env_for(b, "python") do
		b.env[name] = value
	end
end

-- Each package gets its own copy. Workspace members and path sources come from our source, git sources from
-- `deps`
local function unpack(b: Build, o: Options, p: Planned): Path
	local dir = b.build / "sdist" / p.name
	if p.kind == "sdist" then
		b.run { "bsdtar -xf ?/dist/? -C ? --strip-components 1", o.deps, p.file, dir:mkdir() }
	else
		dir:remove()
		local source = if p.file == "" then b.src / (p.path or ".") else b.path(o.deps) / p.file
		source:real():copy(dir)
	end
	return dir
end

-- Builds a wheel into `outdir` for a package that the lock has no wheel for
local function build_locked(b: Build, o: Options, p: Planned, outdir: Path)
	b.log(p.kind, p.name)
	local name, dir = p.name, unpack(b, o, p)
	local override: Override = o.overrides[name] or {}
	local env, cwd = b.env, b.cwd
	b.env, b.cwd = table.clone(env), dir
	for _, patch in override.patches or {} do
		b.run { "patch -p1 -i ?", patch }
	end
	if override.run and override.run ~= "" then
		core.inline(b, `override {name}`, override.run)()
	end
	-- Rust packages have their crates vendored by fetch/pypi_vendor.luau, so cargo needs the same setup as for
	-- a cargo package
	local vendor = b.path(o.deps) / "vendor" / name
	if vendor:exists() then
		cargo.configure_home(b, vendor, b.build / "cargo-home" / name)
		b.env.MATURIN_PEP517_ARGS = `--interpreter {python.versioned_name(b)} --auditwheel skip`
	end
	local known = sys_libs.tables(b).python[name]
	local settings = lists.concat(
		if known and known.configSettings then b.json.pairs(known.configSettings) else {},
		if override.configSettings then b.json.pairs(override.configSettings) else {}
	)
	local args: { string } = {}
	for key, value in b.json.object(settings) do
		table.insert(args, `-C{key}={value}`)
	end
	python.build_wheel(b, outdir, args, override.env)
	b.env, b.cwd = env, cwd
end

-- installer only writes prefix layouts (lib/python3.x/site-packages, bin), so install to a staging directory
-- and move the files. `scripts` keeps the wheel's bin/
local function install_wheel(b: Build, wheel: Path, scripts: boolean)
	local stage = b.build / "stage"
	stage:remove()
	b.run { "python3 -m installer --prefix ? --no-compile-bytecode ?", stage, wheel }
	-- Several wheels can provide parts of one namespace package (sphinxcontrib/, google/), so merge the trees
	for _, dir in python.site_packages { stage } do
		b.run { "cp -rlf ?/. ?", dir, site_packages(b) }
		dir:remove()
	end
	if scripts and (stage / "bin"):exists() then
		local bin = (b.out / "bin"):mkdir()
		for _, f in stage:glob "bin/*" do
			f:move(bin / f.name)
		end
	end
end

-- A shell wrapper, because pyvenv.cfg would need an absolute `home`
local function env_python(b: Build, mode: string)
	local dev = if mode == "dev" then "${REPKGS_PROJECT:+$REPKGS_PROJECT:$REPKGS_PROJECT/src:}" else ""
	local bin = (b.out / "bin"):mkdir();
	(bin / "python3"):write(table.concat({
		"#!/bin/sh",
		'here=$(cd "$(dirname "$0")" && pwd -P)',
		`export PYTHONPATH="{dev}$here/../lib/{b.spec.name}/site-packages$\{PYTHONPATH:+:$PYTHONPATH}"`,
		`exec {cpython(b)}/bin/python3 "$@"`,
		"",
	}, "\n"));
	(bin / "python3"):make_executable();
	(bin / "python"):link "python3"
end

function pyapp.build(b: Build, o: Options)
	local deps = b.path(o.deps)
	local plan: { Planned } = b.json.read(deps / "plan.json")
	local built = (b.build / "wheels"):mkdir()
	-- Build all wheels before installing any, so that a build sees only the build tools
	for _, p in plan do
		if p.kind ~= "wheel" then
			build_locked(b, o, p, built)
		end
	end
	local own_scripts = o.mode ~= "project"
	for _, p in plan do
		if p.kind == "wheel" then
			install_wheel(b, deps / "dist" / p.file, own_scripts)
		end
	end
	for _, wheel in built:glob "*.whl" do
		install_wheel(b, wheel, own_scripts)
	end

	if o.mode == "project" then
		python.build_wheel(b, b.build / "project", {})
		local wheel = b.build:glob("project/*.whl")[1]
		assert(wheel, "the project made no wheel")
		install_wheel(b, wheel, true)
	else
		env_python(b, o.mode)
	end
	-- The test phase already imports these files, so do not wait for finish
	implant(b)
end

function pyapp.test(b: Build, o: Options)
	for _, module in o.check do
		b.run { "python3", "-c", `import {module}`, env = { PYTHONPATH = site_packages(b) } }
	end
end

-- installer wrote a `#!python3` placeholder. Point it to our interpreter and find site-packages relative to the
-- script
function pyapp.install(b: Build, o: Options)
	local interpreter = `#!{cpython(b)}/bin/python3`
	local prelude = "import os, sys; sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "
		.. `'../lib/{b.spec.name}/site-packages'))`
	if o.mode == "dev" then
		prelude ..= "; p = os.environ.get('REPKGS_PROJECT'); sys.path[0:0] = [p, os.path.join(p, 'src')] if p else []"
	end
	for _, f in (b.out / "bin"):children() do
		local lines = if f.kind == "file" then f:lines() else {}
		if lines[1] and string.match(lines[1], "^#!.*python") then
			lines[1] = interpreter
			table.insert(lines, 2, prelude)
			f:write(table.concat(lines, "\n"))
			f:make_executable()
		end
	end
end

return pyapp
