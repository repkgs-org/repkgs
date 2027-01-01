--!strict
-- The VC++ redistributable DLLs (vcruntime140, msvcp140) as a small store path. The launcher of an msvc binary
-- refers to it at run time, which avoids a reference to the whole SDK
local lib = require "../../../bootstrap/lib"

return function(b: lib.Recipe)
	local bin = (b.out / "bin"):mkdir()
	local dlls = b.path(b.attrs.sdk):glob "crt/redist/*.dll"
	assert(#dlls > 0, `{b.attrs.sdk}: no crt/redist/*.dll`)
	for _, dll in dlls do
		dll:copy(bin)
	end
end
