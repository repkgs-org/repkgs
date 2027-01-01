--!strict
-- Runs lints/phases.luau on specs with one mistake each, from the root of the tree: luau-host test.luau
local cli = require "../../tools/cli"
local host = require "../../builder/host"
local strings = require "../../builder/strings"
local types = require "../../builder/types"

return function(raw: any)
	local h = host(raw)
	-- `spec` has the fields that differ from a package without mistakes
	local function lint(spec: string): (number, string)
		local fields = `"file": "pkgs/x/x/package.nix", "options": \{}, "cc": \{}, "phases": []`
		local r = cli.with_temp_dir(h, function(dir): types.Result
			local file = dir / "specs"
			file:write(`[\{{fields}}, \{{fields}, {spec}}]`)
			return h.try { "luau-host lints/phases.luau --specs ?", file }
		end)
		return r.code, r.err
	end
	local function finds(what: string, message: string, spec: string)
		local code, err = lint(spec)
		if code == 0 or not strings.has(err, `pkgs/x/x/package.nix{message}`) then
			error(`FAIL: {what}: exit code {code}, want "{message}" in:\n{err}`, 0)
		end
	end

	finds("unknown option", ": unknown option cmake.flgas", '"options": {"cmake": {"root": ".", "flgas": []}}')
	finds("wrong type", ": option cmake.flags is a string, expected list", '"options": {"cmake": {"flags": "x"}}')
	finds("hardening", ": cc.hardening: unknown fortfy", '"cc": {"hardening": {"fortfy": false}}')
	finds(
		"type of a phase",
		", phase p, line 2: TypeError",
		[["phases": [{"name": "p", "run": "\nlocal n: number = b.out\nb.log(\"\", tostring(n))"}] ]]
	)
	finds(
		"a value inside of a command line",
		", phase p, line 1: text that is split",
		[["phases": [{"name": "p", "run": "b.run { `make {b.out}` }"}] ]]
	)
	finds(
		"a value joined to a command line",
		", phase p, line 1: text that is split",
		[["phases": [{"name": "p", "run": "b.exec { \"make \" .. b.out.text }"}] ]]
	)
	local code, err =
		lint [["options": {"cmake": {"flags": ["x"]}}, "phases": [{"name": "p", "run": "b.out:mkdir()"}] ]]
	if code ~= 0 then
		error(`FAIL: a package without mistakes:\n{err}`, 0)
	end
end
