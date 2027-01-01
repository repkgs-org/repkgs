--!strict
-- Builds the launcher (docs/design.md) as its own store path. bin/<x> links to it on ELF platforms and is a
-- copy on Windows. static-pie, so that the launcher needs no relocation itself. powerpc64 has no static PIE
local lib = require "../../../bootstrap/lib"
local strings = require "../../../builder/strings"
local w = strings.words

return function(b: lib.Recipe)
	local a = b.attrs
	local json = (b.top / "json"):mkdir()
	b.path(a.json_hpp):copy(json / "json.hpp")
	local windows = a.os == "windows"
	local exe = (b.out / "bin"):mkdir() / (if windows then "launch.exe" else "launch")
	-- stylua: ignore
	b.run {
		w "c++ -std=c++23 -O2 -Wall -Wextra -Werror -fno-exceptions -fno-rtti",
		if windows or a.cpu == "powerpc64le" then "-static" else "-static-pie",
		"-isystem", json, "-o", exe, a.launch,
	}
	b.run { "llvm-strip --strip-all ?", exe }
	b.log("launch", `{exe.size} bytes`)
end
