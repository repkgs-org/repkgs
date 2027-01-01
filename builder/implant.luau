--!strict
-- `prebuilt = true`: formatelf gives upstream ELF binaries our dynamic linker, the relocation stub and a
-- RUNPATH. reloc-fixup then treats them like our own builds
local exports = require "./exports"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Build = types.Build
type Path = types.Path

-- Finds ELF files in bin/, lib/ and libexec/. Links are resolved first, because formatelf renames its result
-- over the given path and would turn each link into a copy
local function elf_files(dir: Path): { Path }
	local found: { Path } = {}
	for _, f in dir:glob "{bin,lib,libexec}/**/*" do
		if f.kind == "file" then
			insert(found, f)
		elseif f:exists() and f:real():within(dir) and f:real().kind == "file" then
			insert(found, f:real())
		end
	end
	return lists.filter(lists.unique(found), function(f: Path)
		return f:is_elf()
	end)
end

-- Prepares every dynamically linked ELF file in `dir` (default $out) as our linker would. A launcher that runs
-- ld.so is not enough, because /proc/self/exe would then be ld.so, and bun and node re-exec that. The RUNPATH
-- and the interpreter are padded, so that reloc-fixup can rewrite them in place. Too little padding makes
-- reloc-fixup fail.
-- Pass another `dir` for bindists that run their binaries before they reach $out: ghc's `make install` calls
-- the installed ghc-pkg. Those files get no stub, because it only works after reloc-fixup has run on $out.
-- Repeated runs give the same result
return function(b: Build, dir: Path?)
	local tree = dir or b.out
	local interp = assert(b.platform.interp, `no ld.so for {b.platform.name}`)
	local padded = `{interp.parent}/{string.rep("./", 12)}{interp.name}`
	local lib_dirs = lists.map(lists.concat({ interp.parent }, exports.dirs(b.deps, "libDirs")), tostring)
	local stub = if tree == b.out then { "--set-entry-stub", b.platform.relocStub.text } else {}

	local files = elf_files(tree)
	b.par(files, function(f: Path)
		local headers = b.output { "llvm-readelf --program-headers ?", f }
		-- Skip static executables and object files
		if not strings.has(headers, "DYNAMIC ") then
			return
		end
		-- Keep upstream's $ORIGIN entries, but drop the padding of an earlier run
		local own = b.output({ "formatelf --print-rpath ?", f }):split ":"
		local dirs = lists.unique(lists.filter(lists.concat(lib_dirs, own), function(d: string)
			return d:match "^[/$][^_]" ~= nil
		end))
		local runpath = `{table.concat(dirs, ":")}:/{string.rep("_", #dirs * 48 - 1)}`
		local exe: { string } = if strings.has(headers, "INTERP ")
			then lists.concat(stub, { "--set-interpreter", padded })
			else {}
		f:make_writable()
		b.run { "formatelf ? --set-rpath ? ?", exe, runpath, f }
		b.log("implant", f:from(tree))
	end)
end
