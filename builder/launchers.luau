--!strict
-- Replaces bin/foo with a link to `launch` (pkgs/la/launch). The real file moves to bin/.foo, and
-- bin/.foo.launch is a JSON record with the program and environment to run. Used for scripts, and for programs
-- when dependencies add PATH entries or variables. pe.luau does the same for Windows
local core = require "./core"
local exports = require "./exports"
local lists = require "./lists"
local pe = require "./pe"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Build = types.Build
type Path = types.Path

-- Variables that are the same for every program in bin/
local function runtime_env(b: Build): { core.Var }
	local env: { core.Var } = {}
	local path: { string } = {}
	for _, d in b.dependencies do
		if (d / "bin"):exists() then
			insert(path, `{d}/bin`)
		end
	end
	if #path > 0 then
		insert(env, { name = "PATH", how = "prepend", value = path } :: core.Var)
	end
	for _, d in b.dependencies do
		for name, value in exports.of(b, d).env do
			insert(env, { name = name, how = "default", value = value } :: core.Var)
		end
	end
	return env
end

-- Lets PATH decide which interpreter runs the script
local function by_name(script: Path, program: Path)
	local rest = string.match(script:read(), "\n.*") or ""
	script:write(`#!/usr/bin/env {program.name}{rest}`)
end

-- Splits the #! line into words, without a leading `env`
local function shebang(script: Path): { string }
	local words = strings.words(string.match(script:read(256), "^#!([^\n]*)") or "")
	if words[1] and strings.basename(words[1]) == "env" then
		table.remove(words, 1)
	end
	assert(words[1], `no program in #! of {script}`)
	return words
end

-- Returns the interpreter and its arguments, or nil if the script can stay as it is
local function interpreter(b: Build, script: Path, inject: boolean): { string }?
	local words = shebang(script)
	if words[1] == "/bin/sh" and not inject then
		return nil
	end
	local program = b.cwd / words[1]
	local owners = lists.concat({ b.out }, b.dependencies)
	if program:within(b.out) then
		by_name(script, program) -- a #! line with our build prefix would dangle
	elseif program:within(b.store) then
		if not program:within(owners) then
			b.log("script", `bin/{script.name}: #!{program} is a build tool, not a dependency`)
			by_name(script, program)
			return nil
		end
	elseif words[1] ~= "/bin/sh" then
		local found = lists.filter(owners, function(d: Path)
			return (d / "bin" / program.name):exists()
		end)
		if #found == 0 then
			return nil
		end
		program = found[1] / "bin" / program.name
	end
	words[1] = program.text
	return words
end

-- Runs a program through ld.so, which leaves the ELF file and its interpreter untouched
local function through_ldso(b: Build, env: { core.Var }, real: Path): core.Launch
	local interp = assert(b.platform.interp, `no ld.so for {b.platform.name}`)
	local libs =
		table.concat(lists.map(lists.concat({ interp.parent }, exports.dirs(b.deps, "libDirs")), tostring), ":")
	return { env = env, program = interp, args = { "--argv0", "{self}", "--library-path", libs, real } }
end

-- `real` is where the entry will move. Returns nil if it needs no launcher
local function launch(b: Build, e: Path, real: Path, env: { core.Var }): core.Launch?
	if e:read(2) == "#!" then
		local words = interpreter(b, e, #env > 0)
		if not words then
			return nil
		end
		-- Run a linked script by its real path, because it may locate files through $0
		local script = if e.kind == "link" then e:real() else real
		return { env = env, program = words[1], args = lists.concat(lists.slice(words, 2), { script.text }) :: { any } }
	elseif not e:is_elf() then
		return nil
	elseif b.spec.prebuilt == "ldso" and strings.has(b.output { "llvm-readelf --program-headers ?", e }, "INTERP") then
		return through_ldso(b, env, real)
	end
	return if #env > 0 then { env = env, program = real, argv0 = "{argv0}" } else nil
end

return function(b: Build)
	local bin, env = b.out / "bin", runtime_env(b)
	if b.platform.binfmt == "coff" then
		pe(b, env)
		return
	end
	for _, e in bin:children() do
		local alias = e.kind == "link" and (bin / e.target).parent == bin -- for example python3 -> python3.14
		local done = (bin / `.{e.name}.launch`).kind ~= nil -- made by write_launcher
		if strings.starts(e.name, ".") or alias or done or not e:exists() then
			continue
		end
		local real = bin / `.{e.name}` -- same directory, so that RUNPATHs relative to $ORIGIN still work
		local l = launch(b, e, real, env)
		if l then
			e:move(real)
			core.put_launcher(b, e, l)
			b.log("launcher", `bin/{e.name} -> {b.template(l.program)}`)
		end
	end
end
