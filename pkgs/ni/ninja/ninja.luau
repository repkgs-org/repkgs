--!strict
-- Compiles ninja without its configure.py, which would be a cycle: python needs zlib, and zlib is built with
-- cmake and ninja. So we select the sources ourselves: src/*.cc without tests, benchmarks, re2c inputs, the
-- python browse tool and the other OS's port. Windows also needs the bundled getopt
local lists = require "@builder/lists"
local strings = require "@builder/strings"
local types = require "@builder/types"

local w = strings.words

type Build = types.Build
type Path = types.Path

local ninja = {}

function ninja.build(b: Build)
	local windows = b.platform.os == "windows"
	local sources = (b.src / "src"):files {
		"*.cc",
		"!{*_test,*_perftest,*_bench,*.in,test,browse}.cc",
		if windows then "!*-posix.cc" else "!*-win32.cc",
	}
	sources = lists.filter(sources, function(f: Path)
		return f.parent.name == "src"
	end)
	local flags = w '-O2 -DNDEBUG -fvisibility=hidden -Wno-deprecated -DNINJA_PYTHON="python3"'
	if windows then
		flags = lists.concat(flags, { "-DNOMINMAX", "-D_CRT_SECURE_NO_WARNINGS" })
		table.insert(sources, b.src / "src/getopt.c")
	end

	local objects = b.par(sources, function(s: Path): string
		local compiler = if strings.ends(s.name, ".c") then "cc" else "c++"
		local object = `{s.name:match "^(.*)%."}.o`
		b.run { "? ? -c ? -o ?", compiler, flags, s, object, cwd = b.build }
		return object
	end)
	b.run { "c++ ? -o ninja?", objects, b.platform.ext.exe, cwd = b.build }
end

return ninja
