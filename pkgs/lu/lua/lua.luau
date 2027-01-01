--!strict
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

type Build = types.Build

local lua = {}

-- The Makefile supports mingw but not the msvc ABI. This builds what etc/luavs.bat did: lua54.dll with its
-- import library, lua.exe linked to it, and a static luac.exe, which uses internals that the DLL does not
-- export
function lua.msvc(b: Build)
	b.cwd = b.src / "src"
	local objects: { string } = {}
	for _, line in (b.cwd / "Makefile"):lines() do
		local list = line:match "^CORE_O=(.*)$" or line:match "^LIB_O=(.*)$"
		objects = lists.concat(objects, strings.words(list or ""))
	end
	assert(#objects > 0, "the Makefile has no CORE_O and LIB_O")
	for _, o in lists.concat(objects, { "lua.o", "luac.o" }) do
		b.run { "cc -O2 -DNDEBUG -DLUA_BUILD_AS_DLL -c ? -o ?", strings.replace(o, ".o", ".c"), o }
	end
	b.run { "cc -shared -o lua54.dll ? -Wl,-implib:lua54.lib", objects }
	b.run "cc -o lua.exe lua.o lua54.lib"
	b.run { "cc -o luac.exe luac.o ?", objects }
end

return lua
