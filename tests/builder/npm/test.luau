--!strict
local check = require "@builder/check"
local types = require "@builder/types"

return function(_: types.Build, t: check.Check)
	t.eq("bin gets a launcher", (t.pkg / "bin/test-npm").kind, "link")
	local script = t.pkg / "lib/node_modules/test-npm/cli.js"
	t.eq("installed script keeps #!/usr/bin/env", script:lines()[1], "#!/usr/bin/env node")
	t.ok("debug output exists", t.debug:exists())
	t.eq("debug output is empty", #t.debug:children(), 0)
end
