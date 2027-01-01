--!strict
local check = require "@builder/check"
local strings = require "@builder/strings"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	local python = t.pkg / "bin/python3"
	local out = b.output { python, "-c", "import tproj; tproj.main()", env = { REPKGS_PROJECT = b.env.src } }
	t.eq("devEnv imports the project from REPKGS_PROJECT", out, "tproj-hello 1.0")
	local r = b.try { python, "-c", "import tproj" }
	t.ok("without it the project is not importable", r.code ~= 0 and strings.has(r.err, "ModuleNotFoundError"))
end
