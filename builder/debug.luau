--!strict
-- Splits DWARF into the `debug` output: ELF files by build-id, Mach-O files as .dSYM by UUID
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Path = types.Path
type Elf = { file: Path, id: string, ours: boolean, dwarf: boolean, split: boolean, code: boolean }

-- `text` is the output of llvm-readelf -S -n
local function elf_info(file: Path, text: string): Elf
	local size = text:match "%] %.text%s+PROGBITS%s+%x+ %x+ (%x+)"
	return {
		file = file,
		id = text:match "Build ID: (%x+)" or "",
		ours = strings.has(text, "0xcafe1a7e"), -- any FDO package note, which jig adds to everything it links
		dwarf = strings.has(text, ".debug_info"),
		split = strings.has(text, ".gnu_debuglink"),
		code = size ~= nil and (tonumber(size, 16) or 0) >= 0x100,
	}
end

local function is_macho(f: Path): boolean
	local magic = f:read(4)
	return magic == "\xcf\xfa\xed\xfe" or magic == "\xca\xfe\xba\xbe" -- thin or fat
end

local function linked_files(b: types.Build, is_format: (Path) -> boolean): { Path }
	return lists.filter(b.out:files { "!*.a", "!*.o", "!*.rlib" }, function(f: Path)
		return f.size > 3072 and is_format(f)
	end)
end

local function elf_table(b: types.Build): { Elf }
	local files = linked_files(b, function(f: Path)
		return f:is_elf()
	end)
	local texts = b.par(files, function(f: Path): string
		return b.output { "llvm-readelf -S -n ?", f }
	end)
	local out: { Elf } = {}
	for i, f in files do
		out[i] = elf_info(f, texts[i])
	end
	return out
end

local debug = {}

-- objcopy fails on archives with members that are not object files (LTO bitcode, lib.rmeta). Those keep their
-- DWARF
function debug.strip_archives(b: types.Build, globs: { string })
	local files = b.out:files(globs)
	for i, r in
		b.par(files, function(f: Path): types.Result
			f:make_writable()
			return b.try { "llvm-objcopy --strip-debug ?", f }
		end)
	do
		if r.code ~= 0 then
			b.log("debug", `DWARF left in {files[i].rel}`)
		end
	end
end

-- Our own linked ELF files that have DWARF. Fails when one contains code but no DWARF
local function with_dwarf(b: types.Build): { Elf }
	local elfs = elf_table(b)
	local ours = lists.filter(elfs, function(e: Elf)
		return e.ours and not e.split
	end)
	if #ours < #elfs then
		b.log("debug", `{#elfs - #ours} ELF files not linked here left as they are`)
	end
	for _, e in ours do
		assert(e.dwarf or not e.code, `debug: linked here but no DWARF: {e.file}. Fix that, or debug = false`)
		assert(e.id ~= "" or not e.dwarf, `no build-id: {e.file}`)
	end
	return lists.filter(ours, function(e: Elf)
		return e.dwarf
	end)
end

-- Moves DWARF to lib/debug/.build-id/ and leaves .symtab and a .gnu_debuglink behind. Only touches files with a
-- package note, which jig adds when linking. Code without DWARF is an error, because then the build strips or
-- drops -g. Upstream binaries without a note, copies from a dependency (already split) and stubs with only crt
-- code in .text (libpython3.so) are left alone
function debug.split(b: types.Build)
	debug.strip_archives(b, { "*.a", "*.o" })
	-- The same binary installed twice has one build-id and shares one .debug file
	local groups = lists.group(with_dwarf(b), function(e: Elf)
		return e.id
	end)
	b.par(groups, function(g: { key: string, items: { Elf } })
		local dbg = b.debug / `lib/debug/.build-id/{g.key:sub(1, 2)}/{g.key:sub(3)}.debug`
		dbg.parent:mkdir()
		b.run { "llvm-objcopy --only-keep-debug ? ?", g.items[1].file, dbg }
		for _, e in g.items do
			e.file:make_writable()
			b.run { "llvm-objcopy --strip-debug --add-gnu-debuglink=? ?", dbg, e.file }
		end
	end)
	b.log("debug", `{#groups} files`)
end

type MachO = { file: Path, uuid: string }

-- Returns the UUID if the file has a debug map (N_OSO), which means that we linked it
local function debug_map(b: types.Build, f: Path): string?
	-- llvm-nm may fail, because Java class files start with the magic of a fat Mach-O
	-- ast-grep-ignore: try-unchecked
	if not strings.has(b.try({ "llvm-nm -ap ?", f }).out, " OSO ") then
		return nil
	end
	return string.match(b.output { "llvm-objdump --macho --private-headers ?", f }, "uuid ([%dA-F%-]+)")
end

-- On Mach-O the DWARF stays in the .o files, and the binary only has a debug map that names them. dsymutil must
-- collect it while those files still exist. The map names /build, so it is stripped afterwards
function debug.split_macho(b: types.Build)
	debug.strip_archives(b, { "*.a", "*.o" })
	local ours: { MachO } = {}
	local machos = linked_files(b, is_macho)
	for i, uuid in
		b.par(machos, function(f: Path): string?
			return debug_map(b, f)
		end)
	do
		machos[i]:make_writable()
		insert(ours, { file = machos[i], uuid = uuid })
	end
	if #ours == 0 then
		return
	end
	local groups = lists.group(ours, function(m: MachO)
		return m.uuid
	end)
	local dir = b.debug / "lib/debug"
	b.par(groups, function(g: { key: string, items: { MachO } })
		local bundle = dir / `{g.key}.dSYM`
		b.run { "dsymutil ? -o ?", g.items[1].file, bundle }
		local relocations = bundle / "Contents/Resources/Relocations"
		relocations:remove() -- contains the absolute path of the binary
		for _, m in g.items do
			b.run { "llvm-strip -S ?", m.file }
		end
	end)
	b.log("debug", `{#groups} files`)
end

return debug
