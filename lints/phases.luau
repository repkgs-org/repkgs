--!strict
-- Type checks the inline phases of packages and finds unknown or mistyped options, on all platforms. Run from the
-- root of the repository:
--   luau-host lints/phases.luau pkgs/ab/abc/package.nix…
--   luau-host lints/phases.luau --specs FILE, with lints/phases.nix as JSON, where nothing can evaluate
local cli = require "../tools/cli"
local core = require "../builder/core"
local hardening = require "../builder/hardening"
local host = require "../builder/host"
local lists = require "../builder/lists"
local strings = require "../builder/strings"
local types = require "../builder/types"

type Path = types.Path
type Phase = { name: string, run: string }
type File = { package: string, phase: Phase, path: Path }
-- One package on one platform
type Spec = { file: string, options: { [string]: any }, cc: any, phases: { Phase } }

-- The names that `core.inline` in builder/core.luau gives a phase. A single line, so that line numbers are off
-- by one
local HEADER = 'local types = require("@builder/types"); local core = require("@builder/core"); '
	.. 'local lists = require("@builder/lists"); local strings = require("@builder/strings"); '
	.. "local w, when = strings.words, lists.when; local _ = { core, lists, strings, w, when }; return function(b: types.Build) local _ = b;\n"

local function evaluate(h: types.Host, packages: { string }): { Spec }
	return h.json.decode(h.output {
		"nix-instantiate",
		{ "--read-write-mode", "--eval", "--strict", "--json" },
		{ "--option", "extra-experimental-features", "ca-derivations dynamic-derivations" },
		{ "lints/phases.nix", "--argstr", "files", h.json.encode(packages) },
	})
end

-- Most phases are the same on every platform
local function write(h: types.Host, dir: Path, specs: { Spec }): { File }
	local config = `\{"languageMode": "strict", "aliases": \{"builder": "{h.cwd}/builder"}}`
	(dir / ".luaurc"):write(config)
	local files: { File } = {}
	for _, spec in specs do
		for _, phase in spec.phases do
			table.insert(files, { package = spec.file, phase = phase, path = dir / `{#files + 1}.luau` })
		end
	end
	files = lists.unique(files, function(f)
		return `{f.package}\0{f.phase.name}\0{f.phase.run}`
	end)
	for _, f in files do
		f.path:write(`{HEADER}{f.phase.run}\nend\n`)
	end
	return files
end

-- The checks that prepare.luau and env.luau do at the start of a build
local function option_errors(h: types.Host, spec: Spec): { string }
	local out: { string } = {}
	local function check(f: () -> ())
		local ok, message = pcall(f)
		if not ok then
			-- The position in builder/ does not help
			table.insert(out, `{spec.file}: {string.match(tostring(message), "^/[^ ]*:%d+: (.*)$") or message}`)
		end
	end
	for name, given in spec.options do
		check(function()
			local system = (require :: any)(`../builder/systems/{name}`) :: core.System
			core.merge_options(h :: any, name, system.options, given)
		end)
	end
	check(function()
		hardening.enabled_flags({ binfmt = "elf", hardening = {} } :: any, spec.cc)
	end)
	return out
end

-- lints/luau/words-literal.yml for inline phases, because ast-grep does not look into strings of Nix files
local function no_literal(f: File): { string }
	local out: { string } = {}
	local function report(at: any)
		local _, line = string.gsub(f.phase.run:sub(1, tonumber(at) :: number), "\n", "")
		table.insert(
			out,
			`{f.package}, phase {f.phase.name}, line {line + 1}: text that is split at spaces must be a literal`
		)
	end
	for at in f.phase.run:gmatch "%f[%w_.:]()w%s*%(%s*[^\"'%[%s]" do
		report(at)
	end
	for at, call, rest in f.phase.run:gmatch "%f[%w_.:]()b%.(%l+)[%s%({]*([^\n]*)" do
		local text = rest :: string
		-- `make {target}`, but not `{dir}/make`
		local interpolated = strings.gsub((text:match "^`([^`]*)`") or "", "%b{}", "")
		local joined = text:match '^"[^"]*%s[^"]*"%s*%.%.'
		if table.find({ "run", "output", "try", "exec" }, call :: string) and (joined or interpolated:find "%s") then
			report(at)
		end
	end
	return out
end

-- "/tmp/x/3.luau:5:2-9: (W0) …" becomes "pkgs/ab/abc/package.nix, phase name, line 4: …"
local function located(files: { File }, line: string): string
	for _, f in files do
		local at = `{f.path}:`
		if strings.starts(line, at) then
			local row, message = string.match(line:sub(#at + 1), "^(%d+)[^ ]* (.*)$")
			return if row
				then `{f.package}, phase {f.phase.name}, line {(tonumber(row) :: number) - 1}: {message}`
				else line
		end
	end
	return line
end

return function(raw: any, args: { string })
	local h = host(raw)
	local specs: { Spec } = if args[1] == "--specs" then h.json.read(args[2]) else evaluate(h, args)
	local files: { File } = {}
	local r = cli.with_temp_dir(h, function(dir): types.Result
		files = write(h, dir, specs)
		local paths = lists.map(files, function(f: File)
			return f.path
		end)
		return if #files > 0
			then h.try { "luau-analyze", "--formatter=gnu", paths }
			else { code = 0, out = "", err = "" }
	end)
	local errors: { string } = {}
	for _, spec in specs do
		errors = lists.concat(errors, option_errors(h, spec))
	end
	for _, f in files do
		errors = lists.concat(errors, no_literal(f))
	end
	if r.code ~= 0 then
		local shown = lists.map(strings.lines(r.out .. r.err), function(line): string
			return located(files, line)
		end)
		errors = lists.concat(errors, shown)
	end
	if #errors > 0 then
		-- The same mistake usually shows on several platforms
		error(table.concat(lists.unique(errors), "\n"), 0)
	end
end
