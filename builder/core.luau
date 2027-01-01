--!strict
-- Helpers for build systems and package modules: options, dependency lookup, launchers and #! lines
local exports = require "./exports"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local w = strings.words

type Build = types.Build
type Path = types.Path
type Text = types.Text

-- An entry in a build system's `options`. A default of {} means a list, unless type = "record" makes it an
-- object
export type Option = { default: any, type: string?, nullable: boolean?, doc: string }
export type Phase = (b: Build, o: any) -> ()
export type System = {
	options: { [string]: Option },
	setup: Phase?,
	workdir: ((b: Build, o: any) -> Path)?, -- default: project_dir
	configure: Phase?,
	build: Phase?,
	test: Phase?,
	install: Phase?,
}

-- An environment variable in a launch record. "default" only applies when it is unset, "prepend" puts
-- directories in front
export type Var = { name: string, how: "set" | "default" | "prepend", value: string | { string } }
-- `argv0` defaults to the program
export type Launch = { env: { Var }, program: Text, args: { Text }?, argv0: string? }

local core = {}

-- Decoded JSON objects, including Nix attribute sets, have a metatable. Lists do not
local function type_name(v: any): string
	if type(v) == "table" then
		return if getmetatable(v) then "record" else "list"
	end
	return type(v)
end

-- Merges the package's `<bs>.*` and the defaults of nix/build-systems.nix over the build system's options.
-- Unknown names and wrong types fail here, before any phase runs
function core.merge_options(b: Build, bs: string, options: { [string]: Option }, given: any): any
	local out = {}
	for name, o in options do
		out[name] = if o.type == "record" then b.json.object {} else o.default
	end
	-- json.pairs keeps nulls, which override the default of a nullable option
	for _, pair in b.json.pairs(given or {}) do
		local name: string, value = pair[1], pair[2]
		local o = options[name]
		if not o then
			local known = lists.concat(lists.keys(options), w "root tool deps")
			assert(table.find(known, name), `unknown option {bs}.{name} (have: {table.concat(known, " ")})`)
		elseif value ~= nil then
			local want, got = o.type or type_name(o.default), type_name(value)
			assert(got == want, `option {bs}.{name} is a {got}, expected {want}`)
		end
		if value ~= nil or not o or o.nullable then
			out[name] = value
		end
	end
	return out
end

-- `root` is for monorepos
function core.project_dir(b: Build, root: string?): Path
	return b.src / (root or ".")
end

function core.workdir(b: Build, system: System, o: any): Path
	return if system.workdir then system.workdir(b, o) else core.project_dir(b, o.root)
end

-- Looks up a dependency by its exports name. `why` starts the error message
function core.dep_root(b: Build, name: string, why: string): Path
	for _, d in b.deps do
		if d.name == name then
			return d.root
		end
	end
	return error(`{why}: pkgs.{name} must be in dependencies`, 0)
end

-- Looks up a build dependency by its exports name, for tools that are not found through PATH
function core.tool_root(b: Build, name: string): Path
	for _, d in b.build_dependencies do
		if exports.of(b, d).name == name then
			return d
		end
	end
	return error(`buildPkgs.{name} must be in buildDependencies`, 0)
end

function core.install_bins(b: Build, dir: Path, names: { string })
	local bin = (b.out / "bin"):mkdir()
	for _, name in names do
		(dir / name):real():copy(bin / name)
	end
end

function core.test_jobs(b: Build): string
	local serial = b.spec.tests and b.spec.tests.parallel == false
	return tostring(if serial then 1 else b.njobs)
end

-- Strips /nix/store/…/bin/ from build records such as Config.pm and Makefile.global. The tools are then looked
-- up on PATH wherever the record is used
function core.tools_by_name(text: string): string
	return strings.gsub(text, `/nix/store/{string.rep("[%l%d]", 32)}%-[^/]+/bin/`, "")
end

-- Compiles an inline phase from package.nix. lints/phases.luau type checks these phases and must offer the same
-- names. Errors show the package, `what` and the line
function core.inline(b: Build, what: string, text: string): () -> ()
	local run = b.load(text, `{b.spec.name}, {what}`, w "b core lists strings w when")
	return function()
		run(b, core, lists, strings, strings.words, lists.when)
	end
end

-- Turns `entry` into the launch program (pkgs/la/launch) and writes its record to .<entry>.launch. Paths in the
-- record become relative to the package and the store
function core.put_launcher(b: Build, entry: Path, l: Launch)
	local env = lists.map(l.env, function(var): { any }
		local value: any = var.value
		value = if type(value) == "table" then lists.map(value, b.template) else b.template(value)
		return { var.name, b.json.object { { var.how, value } } }
	end)
	local record = {
		env = b.json.object(env),
		program = b.template(l.program),
		args = if l.args then lists.map(l.args, b.template) else nil,
		argv0 = l.argv0,
	}
	local text = b.json.encode(b.json.record(record, w "env program args argv0"));
	(entry.parent / `.{entry.name}.launch`):write(text)
	local launch = assert(b.platform.launch, `no launch for {b.platform.name}`)
	if b.platform.binfmt == "coff" then
		launch:copy(entry) -- Windows has no dependable symlinks
	else
		entry:link(launch)
	end
end

-- Creates bin/<name>, which runs `program` with `args` before the user's and with `vars` set.
-- For entry points without a #! line, such as Deno modules
function core.write_launcher(b: Build, name: string, program: Text, args: { Text }, vars: { [string]: string }?)
	local entry = (b.out / "bin"):mkdir() / (name .. b.platform.ext.exe)
	local env = lists.map(lists.keys(vars or {}), function(var): Var
		return { name = var, how = "set", value = (vars :: any)[var] }
	end)
	core.put_launcher(b, entry, { env = env, program = program, args = args })
	b.log("launcher", `bin/{name} -> {program}`)
end

local BIN = w "/bin /usr/bin /usr/local/bin"

local function rewrite_shebang(b: Build, line: string, first: boolean): string
	local name, args = line:match "^#! ?/usr/bin/env (%S+)(.*)$"
	if not name and first then
		local dir
		dir, name, args = line:match "^#! ?(%S*)/(%l[%l%d.]*)(.*)$"
		if name == "sh" or name == "env" or not table.find(BIN, dir or "") then
			return line
		end
	end
	-- Keep an interpreter that is not on PATH, so that the failure names it
	local found = if name then b.which(name) else nil
	return if found then `#!{found}{args}` else line
end

-- Scripts are never this large, and reading big binaries is slow
local function scripts(files: { Path }): { Path }
	return lists.filter(files, function(f: Path)
		return f.size < 1024 * 1024
	end)
end

-- The sandbox only has /bin/sh, so other interpreters in #! lines are replaced by the program found on PATH.
-- `/usr/bin/env` lines are matched anywhere in the file because of `ruby -x` stubs, absolute paths only on the
-- first line. mtimes are kept, or make would regenerate files.
-- The original is saved under the hash of the rewritten file for `undo_shebangs`. A marker line in the script
-- itself would break escript
function core.fix_shebangs(b: Build, dir: Path)
	local originals = b.top / "shebangs"
	for _, f in scripts(dir:naming "/bin/") do
		if not f.executable then
			continue
		end
		local text = f:read()
		local lines = text:split "\n"
		for i, line in lines do
			if strings.starts(line, "#!") then
				lines[i] = rewrite_shebang(b, line, i == 1)
			end
		end
		local fixed = table.concat(lines, "\n")
		if fixed ~= text then
			local mtime = f.mtime
			f:write(fixed)
			f:touch(mtime);
			(originals / b.hash(fixed)):write(text)
		end
	end
end

-- Restores the original only for exact copies of files that `fix_shebangs` rewrote, because build systems write
-- #! lines with store paths too. Checks all files, because installers drop the x bit
function core.undo_shebangs(b: Build, dir: Path)
	local originals = b.top / "shebangs"
	if not originals:exists() then
		return
	end
	for _, f in scripts(dir:naming "/nix/store/") do
		local original = originals / f:hash()
		if original:exists() then
			f:write(original:read())
		end
	end
end

return core
