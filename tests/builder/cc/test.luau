--!strict
local check = require "@builder/check"
local strings = require "@builder/strings"
local types = require "@builder/types"

return function(b: types.Build, t: check.Check)
	t.has_debug "bin/hello"
	t.has_debug "lib/libhello.so"
	t.ok("static archive lost its DWARF", not t.has_section("lib/libhello.a", ".debug_info"))
	t.ok("upstream ELF untouched", t.has_section("lib/upstream.so", ".debug_info"))
	t.ok("install map copies a directory", (t.pkg / "share/data/file"):exists())
	t.eq("absolute self symlink made relative", (t.pkg / "lib/libabs.so").target, "libhello.so")
	t.ok("copied dependency library left alone, already split", t.has_section("lib/libcopied.so", ".gnu_debuglink"))
	local dynamic = b.output { "llvm-readelf", "-d", t.pkg / "lib/libcopied.so" }
	t.ok("copied dependency library keeps a RUNPATH that reaches libc", strings.has(dynamic, "sysroot"))
	t.ok(".la removed", not (t.pkg / "lib/libhello.la"):exists())
end
