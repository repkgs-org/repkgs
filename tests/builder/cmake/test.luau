--!strict
local check = require "@builder/check"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	t.has_debug "bin/hello"
	t.has_debug "lib/libgreet.so.1.2"
	t.ok("lib/, not lib64/", (t.pkg / "lib/libgreet.so"):exists())
	t.eq("soname links relative", (t.pkg / "lib/libgreet.so.1").target, "libgreet.so.1.2")
	local config = (t.pkg / "lib/cmake/greet/greetConfig.cmake"):read()
	t.ok("exported libm not a sysroot path", not config:match 'sysroot%-[^"]*/libm%.')
	t.ok("exports.json not at the root, where packages would clash on it", not (t.pkg / "exports.json"):exists())
	local e = b.json.read(t.pkg / "nix-support/exports.json")
	t.ok("exports: include dir", table.find(e.includeDirs, "include") ~= nil)
	t.ok("exports: pkgconfig dir", table.find(e.pkgconfigDirs, "lib/pkgconfig") ~= nil)
	t.ok("exports: libs", table.find(e.libs, "greet") ~= nil)
end
