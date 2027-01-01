--!strict
local check = require "@builder/check"
local types = require "@builder/types"

return function(_: types.Build, t: check.Check)
	local extension = t.pkg:glob("lib/python3*/site-packages/tpy/_speed*.so")[1]
	t.ok("the extension is installed", extension ~= nil)
	t.has_debug(extension.rel)
	t.eq("console script gets a launcher", (t.pkg / "bin/tpy-hello").kind, "link")
	t.eq("no pyc with build paths", #(t.pkg / "lib"):naming "/build", 0)
end
