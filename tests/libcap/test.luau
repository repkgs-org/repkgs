--!strict
-- libcap.so and libpsx.so must be plain libraries. In their executable form .interp has the absolute store path
-- of glibc. Relocation does not rewrite that in a library, so a closure copied elsewhere would still name the
-- store
local check = require "@builder/check"
local strings = require "@builder/strings"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	for _, name in { "libcap.so", "libpsx.so" } do
		local file = (t.pkg / "lib" / name):real()
		local headers = b.output { "llvm-readelf --program-headers --wide ?", file }
		t.ok(`{name} has no interpreter`, not strings.has(headers, "INTERP"))
		t.ok(`{name} names no store directory`, not strings.has(file:read(), `{t.pkg.parent}/`))
	end
end
